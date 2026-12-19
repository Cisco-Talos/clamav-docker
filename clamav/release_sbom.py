"""Attach a combined image and ClamAV SPDX SBOM to each platform manifest."""

import argparse
import hashlib
import json
from pathlib import Path
import re
import subprocess
import tempfile

SPDX_TYPE = "application/spdx+json"
BUILDX_INSPECT = ("docker", "buildx", "imagetools", "inspect")
INSTALLED_SBOM = "/usr/share/clamav/sbom.spdx.json"


def run(*args, cwd=None):
    return subprocess.check_output(args, text=True, cwd=cwd).strip()


def image_platforms(reference):
    index = json.loads(run(*BUILDX_INSPECT, "--raw", reference))
    platforms = {}
    for manifest in index["manifests"]:
        platform = manifest.get("platform", {})
        if platform.get("os") != "linux":
            continue  # BuildKit attestation manifests have platform unknown/unknown.
        name = "/".join(platform[field] for field in ("os", "architecture", "variant") if platform.get(field))
        digest = manifest["digest"]
        if name in platforms or not re.fullmatch(r"sha256:[0-9a-f]{64}", digest):
            raise ValueError(f"Unexpected platform descriptor for {reference}: {manifest}")
        platforms[name] = digest
    if not platforms:
        raise ValueError(f"Could not identify image platforms for {reference}")
    return platforms


def read_installed_sbom(reference, platform, directory, source_libxml2):
    container = run("docker", "create", "--platform", platform, reference)
    try:
        target = directory / "installed.spdx.json"
        run("docker", "cp", f"{container}:{INSTALLED_SBOM}", str(target))
        doc = json.loads(target.read_text(encoding="utf-8"))
        if source_libxml2:
            provenance = directory / "libxml2-source.txt"
            run("docker", "cp", f"{container}:/usr/share/clamav/libxml2-source.txt", str(provenance))
            version, digest = provenance.read_text(encoding="utf-8").split()
            add_libxml2(doc, version, digest)
        return doc
    finally:
        run("docker", "rm", container)


def add_libxml2(doc, version, digest):
    if not re.fullmatch(r"[0-9]+\.[0-9]+\.[0-9]+", version) or not re.fullmatch(r"[0-9a-f]{64}", digest):
        raise ValueError("Invalid libxml2 source version or digest")
    series = version.rsplit(".", 1)[0]
    spdx_id = "SPDXRef-Alpine-Libxml2"
    doc["packages"].append({
        "SPDXID": spdx_id,
        "name": "libxml2",
        "versionInfo": version,
        "downloadLocation": f"https://download.gnome.org/sources/libxml2/{series}/libxml2-{version}.tar.xz",
        "filesAnalyzed": False,
        "checksums": [{"algorithm": "SHA256", "checksumValue": digest}],
        "licenseConcluded": "NOASSERTION",
        "licenseDeclared": "NOASSERTION",
        "copyrightText": "NOASSERTION",
    })
    doc["relationships"].append({
        "spdxElementId": "SPDXRef-ClamAV",
        "relationshipType": "DYNAMIC_LINK",
        "relatedSpdxElement": spdx_id,
    })


def combine(image, clamav, platform, digest):
    if image["spdxVersion"] not in {"SPDX-2.2", "SPDX-2.3"} or clamav["spdxVersion"] != "SPDX-2.3":
        raise ValueError("Unsupported image or ClamAV SPDX version")
    roots = image.get("documentDescribes", [])
    if not roots:
        roots = sorted({
            edge["relatedSpdxElement"] for edge in image.get("relationships", [])
            if edge["spdxElementId"] == image["SPDXID"] and edge["relationshipType"] == "DESCRIBES"
        })
    if not roots or clamav["documentDescribes"] != ["SPDXRef-ClamAV"]:
        raise ValueError("Missing image or ClamAV root package")
    # Syft may also catalog the embedded SBOM. Use the original build
    # inventory for those packages so its dependency edges and metadata
    # are preserved without duplicating their entries.
    imported = {
        item["SPDXID"] for item in image["packages"]
        if item.get("sourceInfo") == f"acquired package info from SBOM: {INSTALLED_SBOM}"
    }
    # This is a package-level inventory. BuildKit's file records can omit the
    # SHA-1 checksums required for SPDX 2.3 file entries.
    removed = imported | {
        item["SPDXID"] for section in ("files", "snippets") for item in image.pop(section, [])
    }
    image["packages"] = [item for item in image["packages"] if item["SPDXID"] not in imported]
    for item in image["packages"]:
        item["filesAnalyzed"] = False
        for field in ("hasFiles", "packageVerificationCode", "licenseInfoFromFiles"):
            item.pop(field, None)
    image["relationships"] = [
        edge for edge in image.get("relationships", [])
        if edge["spdxElementId"] not in removed and edge["relatedSpdxElement"] not in removed
    ]
    existing_ids = {item["SPDXID"] for item in image["packages"]}
    if set(roots) - existing_ids:
        raise ValueError("Image document describes an unknown package")
    ids = {
        item["SPDXID"]: "SPDXRef-ClamAV-Build-" + item["SPDXID"].removeprefix("SPDXRef-")
        for item in clamav["packages"]
    }
    if set(ids.values()) & existing_ids or len(ids) != len(clamav["packages"]):
        raise ValueError("Conflicting SPDX package identifiers")
    if clamav.get("files") or clamav.get("externalDocumentRefs") or clamav.get("snippets"):
        raise ValueError("Expected a package-only ClamAV build SBOM")
    root = ids["SPDXRef-ClamAV"]
    image["spdxVersion"] = "SPDX-2.3"
    image["name"] = f"ClamAV container {platform} {digest}"
    image["documentNamespace"] = (
        "https://github.com/Cisco-Talos/clamav-docker/spdx/" + digest.replace(":", "-")
    )
    image["creationInfo"]["creators"].append("Tool: ClamAV container SBOM generator")
    image["packages"].extend({**item, "SPDXID": ids[item["SPDXID"]]} for item in clamav["packages"])
    relationships = image.setdefault("relationships", [])
    relationships.extend(
        {"spdxElementId": item, "relationshipType": "CONTAINS", "relatedSpdxElement": root}
        for item in roots
    )
    for edge in clamav["relationships"]:
        relationships.append({
            **edge,
            "spdxElementId": ids[edge["spdxElementId"]],
            "relatedSpdxElement": ids[edge["relatedSpdxElement"]],
        })
    return image


def publish(directory, references, source_libxml2):
    indices = {}
    for reference in references:
        repository = reference.rsplit(":", 1)[0]
        index_digest = run("oras", "resolve", reference)
        index = f"{repository}@{index_digest}"
        if repository in indices and indices[repository] != index:
            raise ValueError(f"Published image aliases differ for {reference}")
        indices[repository] = index
    primary = next(iter(indices.values()))
    platforms = image_platforms(primary)
    for index in indices.values():
        if image_platforms(index) != platforms:
            raise ValueError(f"Published image platforms differ for {index}")
    directory.mkdir(parents=True, exist_ok=True)
    inventories = json.loads(run(*BUILDX_INSPECT, "--format", "{{json .SBOM}}", primary))
    report = []
    with tempfile.TemporaryDirectory() as temp:
        for platform, digest in sorted(platforms.items()):
            reference = f"{next(iter(indices))}@{digest}"
            # The attestation belongs to the index that lists this platform.
            image = inventories.get("SPDX") if len(platforms) == 1 else None
            image = image or inventories.get(platform, {}).get("SPDX")
            if not image:
                raise ValueError(f"Missing BuildKit SBOM for {platform} {digest}")
            clamav = read_installed_sbom(reference, platform, Path(temp), source_libxml2)
            sbom = combine(image, clamav, platform, digest)
            filename = f"{platform.replace('/', '-')}.spdx.json"
            content = (json.dumps(sbom, sort_keys=True, indent=2) + "\n").encode("utf-8")
            (directory / filename).write_bytes(content)
            for repository in indices:
                subject = f"{repository}@{digest}"
                attachment = run(
                    "oras", "attach", "--artifact-type", SPDX_TYPE, "--format", "go-template",
                    "--template", "{{.digest}}", subject, f"{filename}:{SPDX_TYPE}", cwd=directory,
                )
                discovered = json.loads(run(
                    "oras", "discover", "--format", "json", "--depth", "1",
                    "--artifact-type", SPDX_TYPE, subject,
                ))
                if attachment not in {item["digest"] for item in discovered["referrers"]}:
                    raise ValueError(f"Could not discover attached SBOM for {subject}")
                report.append({
                    "image": subject,
                    "platform": platform,
                    "sbom": filename,
                    "sbomSha256": hashlib.sha256(content).hexdigest(),
                    "referrer": attachment,
                })
    (directory / "digests.json").write_text(json.dumps(report, indent=2) + "\n", encoding="utf-8")


if __name__ == "__main__":
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--source-libxml2", action="store_true")
    parser.add_argument("directory", type=Path)
    parser.add_argument("references", nargs="+")
    args = parser.parse_args()
    publish(args.directory, args.references, args.source_libxml2)
