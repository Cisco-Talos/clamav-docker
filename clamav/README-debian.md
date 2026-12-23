# ClamAV in Docker

ClamAV can be run within a Docker container. This provides isolation from other
processes by running it in a containerized environment. If new or unfamiliar
with Docker, containers or cgroups see [docker.com](https://www.docker.com).

## Images and tags

[`clamav/clamav`](https://hub.docker.com/r/clamav/clamav/tags) is the
canonical image repository. The [repository tag table](../README.md)
lists the maintained and development variants.

Debian images support Linux on `amd64`, `arm64` and `ppc64le`. Use
`clamav/clamav:unstable` for a development image with signatures or
`clamav/clamav:unstable_base` to download signatures on first startup.

The `clamav/clamav-debian` repository is deprecated and its existing
1.4 and 1.5 tags remain supported. Docker Hub has no automatic redirect
to the canonical repository. To keep rootful behavior, replace an
existing `clamav/clamav-debian:1.5` with `clamav/clamav:1.5-debian`.
Replace `clamav/clamav-debian:1.5_base` with
`clamav/clamav:1.5_base-debian`. Use the same mapping for other
maintained feature and patch versions.

## Unprivileged images

ClamAV 1.4 and 1.5 retain rootful startup on existing tags. The Debian
preview opts into non-root startup. For ClamAV 1.5, use
`clamav/clamav:1.5-debian-unprivileged` with preloaded signatures or
`clamav/clamav:1.5_base-debian-unprivileged` with a database volume.
The same suffixes apply to ClamAV 1.4 and published patch versions.
Public ECR uses the same tags.

The generic Debian development tags and explicit Alpine development tags
run as non-root by default. The planned ClamAV 1.6 release will make
non-root startup the default for normal tags and move the `stable` and
`latest` aliases with that release.

Both Alpine and Debian unprivileged images use numeric UID:GID
**`1000:1000`**. This is the user inside the container. Docker Engine rootless
mode is configured separately. The fixed identity supports least-privilege
deployments, for example with Kubernetes `runAsNonRoot: true`,
`allowPrivilegeEscalation: false`, and all capabilities dropped.

### Persisting state with a non-root image

Use a new named volume for the signature databases. The container needs
write access to `/var/lib/clamav`, `/var/log/clamav`, and its private runtime
directory `/run/clamav` (mode `0700`). Only the database directory typically
needs to be persisted.

```sh
docker volume create clamav-db
docker run --rm --name clamav \
  --mount source=clamav-db,target=/var/lib/clamav \
  clamav/clamav:1.5-debian-unprivileged
```

For a database bind mount, create a dedicated directory writable by
`1000:1000` before starting the container. For an existing root-owned volume,
stop the old container, back up the data, and migrate ownership once.
For example, with a Docker-managed database volume named `clamav-db`:

```sh
docker run --rm --user 0:0 --entrypoint chown \
  --mount source=clamav-db,target=/var/lib/clamav \
  clamav/clamav:1.5-debian-unprivileged -R 1000:1000 /var/lib/clamav
```

Use the equivalent host ownership change on a dedicated bind-mount directory.
The unprivileged entrypoint leaves mount ownership untouched during startup.
If you mount config files, keep them readable by the container user.
For volume drivers or shared storage that restrict ownership changes, have the
storage administrator provision access for UID:GID `1000:1000`.

## Building the ClamAV image

While it is recommended to pull the image from our
[Docker Hub registry](https://hub.docker.com/r/clamav/clamav-debian), some may
want to build the image locally instead.

To do so, you must get a copy of the ClamAV source code such as a gitclone of
the [ClamAV GitHub source](https://github.com/Cisco-Talos/clamav).
Then copy in the relevant `Dockerfile` and `scripts/` directory for your
ClamAV version from
[the ClamAV Docker repository](https://github.com/Cisco-Talos/clamav-docker/tree/main/clamav).
Then you can build your image. E.g.:
```bash
git clone https://github.com/Cisco-Talos/clamav-docker.git
git clone --depth 1 https://github.com/Cisco-Talos/clamav.git --branch rel/1.5

cp -r clamav-docker/clamav/1.5/debian/Dockerfile clamav/.
cp -r clamav-docker/clamav/1.5/debian/scripts clamav/.
cd clamav

docker build --tag "clamav:TICKET-123" .
```

For a local 1.4 or 1.5 build, the default final target provides legacy
rootful startup. Use `docker build --target runtime-unprivileged ...` to
build the non-root image. The unstable Dockerfile defaults to that target.

## Running ClamD

To run `clamd` in a Docker container, first, an image either has to be built
or pulled from a Docker registry.

### Running ClamD using the official ClamAV images from Docker Hub

To pull the ClamAV "unstable" image from Docker Hub, run:

```bash
docker pull clamav/clamav:unstable
```

> _Tip_: Use `1.5-debian-unprivileged` to try the maintained-release preview.

To pull _and run_ the official ClamAV images from the Docker Hub registry,
try the following command:

```bash
docker run \
    --interactive \
    --tty \
    --rm \
    --name "clam_container_01" \
    clamav/clamav:unstable
```

The above creates an interactive container with the current TTY connected to
it. This is optional but useful when getting started as it allows one to
directly see the output and, in the case of `clamd`, send `ctrl-c` to close the
container. The `--rm` parameter ensures the container is cleaned up again after
it exits and the `--name` parameter names the container, so it can be
referenced through other (Docker) commands, as several containers of the same
image can be started without conflicts.

> _Note_: Pulling is not always required. `docker run` will pull the image
if it cannot be found locally. `docker run --pull always` will always pull
beforehand to ensure the most up-to-date container is being used.
Do not use `--pull always` with the larger ClamAV images.

> _Tip_: It's common to see `-it` instead of `--interactive --tty`.

In some situations it may be desirable to set (any of) the containers to a
specific timezone. The `--env` parameter can be used to set the `TZ` variable
to change the default of `Etc/UTC`.

### Running ClamD using a Locally Built Image

You can run a container using an image built locally
([see "Building the ClamAV Image"](#building-the-clamav-image)). Just run:
```bash
docker run -it --rm \
    --name "clam_container_01" \
    clamav:TICKET-123
```

### Persisting the virus database (volume)

The virus database in `/var/lib/clamav` is by default unique to each container
and thus is normally not shared. For simple setups this is fine, where only one
instance of `clamd` is expected to run in a dockerized environment. However
some use cases may want to efficiently share the database or at least persist
it across short-lived ClamAV containers.

To do so, you have two options:

1. Create a [Docker volume](https://docs.docker.com/storage/volumes/) using the
   `docker volume` command.
   Volumes are completely managed by Docker and are the best choice for
   creating a persistent database volume.

   For example, create a "clam_db" volume:
   ```bash
   docker volume create clam_db
   ```

   Then start one or more containers using this volume. The first container
   to use a new database volume will download the full database set. Subsequent
   containers will use the existing databases and may update them as needed:
   ```bash
   docker run -it --rm \
       --name "clam_container_01" \
       --mount source=clam_db,target=/var/lib/clamav \
       clamav/clamav:unstable_base
   ```

2. Create a [Bind Mount](https://docs.docker.com/storage/bind-mounts/) that
   maps a file system directory to a path within the container.
   Bind Mounts depend on the directory structure, permissions, and operating
   system of the Docker host machine.

   Run the container with these arguments to mount the a directory from your host
   environment as a volume in the container.
   ```bash
       --mount type=bind,source=/path/to/databases,target=/var/lib/clamav
   ```

   When doing this, it's best to use the `<version>_base` image tags so as to
   save on bandwith. E.g.:
   ```bash
   docker run -it --rm \
       --name "clam_container_01" \
       --mount type=bind,source=/path/to/databases,target=/var/lib/clamav \
       clamav/clamav:unstable_base
   ```

   > Legacy rootful images change ownership to their internal `clamav` user
   > during startup, including on a bind mount. For non-root images, follow
   > the [volume provisioning and migration instructions](#persisting-state-with-a-non-root-image).

If you're thinking about running multiple containers that share a single
database volume, [here are some notes on how this might work](#multiple-containers-sharing-the-same-mounted-databases).

## Running Clam(D)Scan

Scanning files using `clamscan` or `clamdscan` is possible in various ways with
Docker. This section briefly describes them, but the other sections of this
document are best read before hand to better understand some of the concepts.

One important aspect is however to realize that Docker by default does not have
access to any of the hosts files. And so to scan these within Docker, they need
to be mounted with a [bind mount](https://docs.docker.com/storage/bind-mounts/)
to be made accessible.

For example, running the container with these arguments ...
```bash
    --mount type=bind,source=/path/to/scan,target=/scandir
    --mount type=bind,source=/path/to/scan,target=/scandir
```
... would make the hosts file/directory `/path/to/scan` available in the
container as `/scandir` and thus invoking `clamscan` would thus be done on
`/scandir`.

Note that while technically possible to run either scanners via `docker exec`
this is not described as it is unlikely the container has access to the files
to be scanned.

### ClamScan

Using `clamscan` outside of the Docker container is how normally `clamscan` is
invoked. To make use of the available shared dockerized resources however, it
is possible to expose the virus database and share that for example. E.g. it
could be possible to run a Docker container with only the `freshclam` daemon
running, and share the virus database directory `/var/lib/clamav`. This could
be useful for file servers for example, where only `clamscan` is installed on
the host, and `freshclam` is managed in a Docker container.

> _Note_: Running the `freshclam` daemon separated from `clamd` is less
recommended, unless the `clamd` socket is shared with `freshclam` as
`freshclam` would not be able to inform `clamd` of database updates.

### Dockerized ClamScan

To run `clamscan` in a Docker container, the Docker container can be invoked
as:
```bash
docker run -it --rm \
    --mount type=bind,source=/path/to/scan,target=/scandir \
    clamav/clamav:unstable \
    clamscan /scandir
```

However, this will use whatever signatures are found in the image, which may be
slightly out of date. If using `clamscan` in this way, it would be best to use
a [database volume](#running-with-a-mounted-database-directory-volume) that is
up-to-date so that you scan with the latest signatures. E.g.:
```bash
docker run -it --rm \
    --mount type=bind,source=/path/to/scan,target=/scandir \
    --mount type=bind,source=/path/to/databases,target=/var/lib/clamav \
    clamav/clamav:unstable_base \
    clamscan /scandir
```

### ClamDScan

As with `clamscan`, `clamdscan` can also be run when installed on the host, by
connecting to the dockerized `clamd`. This can be done by either pointing
`clamdscan` to the exposed TCP/UDP port or unix socket.

### Dockerized ClamDScan

Running both `clamd` and `clamdscan` is also easily possible, as all that is
needed is the shared socket between the two containers. The only caveat here
is to:
1. mount the files to be scanned in the container that will run `clamd`, or
2. mount the files to be scanned in the container that will `clamdscan` run if
   using `clamdscan --stream`. The `--stream` option will be slower, but
   enables submitting files from a different machine on a network.

For example:
```bash
docker run -it --rm \
    --mount type=bind,source=/path/to/scan,target=/scandir \
    --mount type=bind,source=/var/lib/docker/data/clamav/sockets/,target=/tmp
    clamav/clamav:unstable
```

```bash
docker run -it --rm \
    --mount type=bind,source=/path/to/scan,target=/scandir \
    --mount type=bind,source=/var/lib/docker/data/clamav/sockets/,target=/run/clamav/
    clamav/clamav:unstable_base \
    clamdscan /scandir
```

## Controlling the container

The ClamAV container actually runs both `freshclam` and `clamd` daemons by
default. Optionally available to the container is ClamAV's milter daemon.
To control the behavior of the services started within the container, the
following flags can be passed to the `docker run` command with the
`--env` (`-e`) parameter.

* CLAMAV_NO_CLAMD [true|**false**] Do not start `clamd`.
  (default: start `clamd`)
* CLAMAV_NO_FRESHCLAMD [true|**false**] Do not start the `freshclam` daemon.
  (default: start the `freshclam` daemon)
* CLAMAV_NO_MILTERD [**true**|false] Do not start the `clamav-milter` daemon.
  (default: start the `clamav-milter` daemon )
* CLAMD_STARTUP_TIMEOUT [integer] Seconds to wait for `clamd` to start.
  (default: 1800)
* FRESHCLAM_CHECKS [integer] `freshclam` daily update frequency.
  (default: once per day)

So to additionally also enable `clamav-milter`, the following flag can be
added:
```bash
    --env 'CLAMAV_NO_MILTERD=false'
```

Furthermore, all the configuration files that live in `/etc/clamav` can be
overridden by doing a volume-mount to the specific file. The following argument
can be added for this purpose. The example uses the entire configuration
directory, but this can be supplied multiple times if individual files deem to
be replaced.
```bash
    --mount type=bind,source=/full/path/to/clamav/,target=/etc/clamav
```

An unprivileged ClamD-only container with a usable database can mount only
`clamd.conf` under `/etc/clamav`. A FreshClam-only container needs only
`freshclam.conf`. If a directory mount hides the bundled CVD verification
certificates, the entrypoint uses a copy from the image. Set
`CVD_CERTS_DIR` to use a different certificate directory.

In unprivileged images, the milter uses the endpoints set by `ClamdSocket` in
`clamav-milter.conf`. When that setting is absent, the entrypoint derives an
endpoint from the runtime ClamD configuration.

When starting ClamD without a usable signature database, the entrypoint
needs a successful initial download even if the FreshClam daemon is
disabled. With a usable database, unprivileged images start ClamD during
an update outage and let FreshClam retry in the background.

### Automatically apply environment variables to configurations

Use `CLAMD_CONF_*` and `FRESHCLAM_CONF_*` to set configuration options.
Rootful images apply the overrides under `/etc/clamav`. Non-root images
write runtime copies under `/run/clamav`. When both services run together,
FreshClam uses the runtime ClamD config for reload notifications. In a
FreshClam-only container, use `NotifyClamd` in `freshclam.conf` or
`FRESHCLAM_CONF_NotifyClamd` to point to a readable ClamD config that describes
the scanner's shared socket or reachable TCP endpoint.
Set `DatabaseDirectory` in both configs when relocating the databases. On
non-root images, an empty override removes the setting. Set
`CLAMD_CONF_LocalSocket=` for a TCP-only listener.

#### Usage Example

To update ClamAV and FreshClam configurations using environment variables, run the container with the `-e` flag:

```bash
docker run --rm -e CLAMD_CONF_LogTime=no -e CLAMD_CONF_MaxThreads=5 \
  -e FRESHCLAM_CHECKS=24 clamav/clamav:1.5-debian-unprivileged
```

ClamD uses the settings in `/run/clamav/clamd.conf`. FreshClam checks for
updates 24 times per day.

How It Works

- **Prefix**: Use `CLAMD_CONF_` for ClamAV settings and `FRESHCLAM_CONF_` for FreshClam settings.
- **Key/Value Mapping**: The part after the prefix is the configuration key, and the environment variable's value is applied in the respective config file.

For example, `CLAMD_CONF_LogTime=no` becomes `LogTime no` in `clamd.conf`, and `FRESHCLAM_CONF_Checks=24` becomes `Checks 24` in `freshclam.conf`.

The script processes these variables on container startup, replacing existing keys or appending new ones as needed.


## Connecting to the container

### Executing commands within a running container

To connect to a running ClamAV container, `docker exec` can be used to run a
command on an already running container. To do so, the name needs to be either
obtained from `docker ps` or supplied during container start via the `--name`
parameter. The most interesting command in this case can be `clamdtop`.
```bash
docker exec --interactive --tty "clamav_container_01" clamdtop
```
Alternatively, a shell can be started to inspect and run commands within the
container as well.
```bash
docker exec --interactive --tty "clamav_container_01" /bin/sh
```

### Unix sockets

Non-root images use `/run/clamav/clamd.sock` in the private runtime
directory. Use TCP or explicitly set `CLAMD_CONF_LocalSocket` to a socket
file in an appropriately provisioned shared directory. The following
legacy rootful example uses the default socket under `/tmp`.

The default socket for `clamd` is located inside the container as
`/tmp/clamd.sock` and can be connected to when exposed via a Docker
volume mount. To ensure, that `clamd` within the container can freely create
and remove the socket, the path for the socket is to be volume-mounted, to
expose it for others on the same host to use. The following volume can be used
for this purpose. Do ensure that the directory on the host actually exists and
clamav inside the container has permission to access it.
Caution is required when managing permissions, as incorrect permission could
open clamd for anyone on the host system.
```bash
    --mount type=bind,source=/var/lib/docker/data/clamav/sockets/,target=/run/clamav/
```

> _Note_: If you override the `LocalSocket` option with a custom `clamd.conf`
config file, then you may find the `clamd.sock` file in a different location.

With the socket exposed to the host, any other service can now talk to `clamd`
as well. If for example `clamdtop` where installed on the local host, calling
```bash
clamdtop "/var/lib/docker/data/clamav/sockets/clamd.sock"
```
should work just fine. Likewise, running `clamdtop` in a different container,
but sharing the socket will equally work. While `clamdtop` works well as an
example here, it is of course important to realize, this can also be used to
connect a mail server to `clamd`.

### TCP

ClamAV in the official Docker images is configured to listen for TCP
connections on these ports:
- `clamd`: 3310
- `clamav-milter`: 7357

While `clamd` and `clamav-milter` will listen on the above TCP ports, Docker
does not expose these by default to the host.
Only within containers can these ports be accessed. To expose, or "publish",
these ports to the host, and thus potentially over the (inter)network, the
`--publish` (or `--publish-all`) flag to `docker run` can be used. While more
advanced/secure mappings can be done as per documentation, the basic way is to
`--publish [<host_port>:]<container_port>` to make the port available to the
host.
```bash
    --publish 73310:3310 \
    --publish 7357
```
The above would thus publish the milter port 3310 as 73310 on the host and the
clamd port 7357 as a random to the host. The random port can be inspected via
`docker ps`.

> **Warning**: Extreme caution is to be taken when using `clamd` over TCP as
there are no protections on that level. All traffic is un-encrypted. Extra
care is to be taken when using TCP communications.

## Container ClamD health-check

In unprivileged images, normal service startup checks ClamD at the
configured socket or TCP endpoint. With `CLAMAV_NO_CLAMD=true`, the
ClamD probe is skipped. An explicit command such as `sleep 600` leaves
the container healthy while it runs because the entrypoint skips the
ClamD probe. A healthy status here means the custom command is running.
Use `--no-healthcheck` for custom commands on legacy rootful images
or when using `--entrypoint` to bypass the image entrypoint.

The legacy rootful probe sends a ping to ClamD on port 3310. Inspect
health-check results with `docker inspect`. Both startup modes allow time
for ClamD to load signatures before failed probes count against health.

## Performance

The performance impact of running `clamd` in Docker is negligible. Docker is
in essence just a wrapper around Linux's cgroups and cgroups can be thought of
as `chroot` or FreeBSD's `jail`. All code is executed on the host without any
translation. Docker does however do some isolation (through cgroups) to isolate
the various systems somewhat.

Of course, nothing in life is free, and so there is some overhead. Disk-space
being the most prominent one. The Docker container might have some duplication
of files for example between the host and the container. Furthermore, also RAM
memory may be duplicated for each instance, as there is no RAM-deduplication.
Both of which can be solved on the host however. A filesystem that supports
disk-deduplication and a memory manager that does RAM-deduplication.

The base container in itself is already very small ~16 MiB, at the time of this
writing, this cost is still very tiny, where the advantages are very much worth
the cost in general.

The container including the virus database is about ~240 MiB at the time of
this writing.

## Bandwidth

Please, be kind when using 'free' bandwidth, both for the virus databases
but also the Docker registry. Try not to download the entire database set or
the larger ClamAV database images on a regular basis.

## Advanced container configurations

### Multiple containers sharing the same mounted databases

You can run multiple containers that share the same database volume, but be
aware that the FreshClam daemons on each would compete to update the databases.
Most likely, one would update the databases and trigger its ClamD to load the
new databases, while the others would be oblivious to the new databases and
would continue with the old signatures until the next ClamD self-check.

This is fine, honestly. It won't take that long before the new signatures are
detected by ClamD's self-check and the databases are reloaded automatically.

To reload the databases on all ClamD containers immediately after an update,
you could [disable the FreshClam daemon](#controlling-the-container) when you
start the containers. Later, use `docker exec` to perform an update and again
as needed to have ClamD load updated databases.

> _Note_: This really isn't necessary but you could do this if you wish.

Exactly how you orchestrate this will depend on your environment.
You might do something along these lines:

1. Create a "clam_db" volume, if you don't already have one:
   ```bash
   docker volume create clam_db
   ```

2. Start your containers:
   ```bash
   docker run -it --rm \
       --name "clam_container_01" \
       --mount source=clam_db,target=/var/lib/clamav \
       --env 'CLAMAV_NO_FRESHCLAMD=true' \
       clamav/clamav:unstable_base
   ```
   Wait for the first one to download the databases (if it's a new database
   volume). Then start more:
   ```bash
   docker run -it --rm \
       --name "clam_container_02" \
       --mount source=clam_db,target=/var/lib/clamav \
       --env 'CLAMAV_NO_FRESHCLAMD=true' \
       clamav/clamav:unstable_base
   ```
3. Check for updates, as needed:
   ```bash
   docker exec -it clam_container_01 freshclam --on-update-execute=EXIT_1 || \
   if [ $? == 1 ]; then \
       docker exec -it clam_container_01 clamdscan --reload; \
       docker exec -it clam_container_02 clamdscan --reload; \
   fi
   ```
