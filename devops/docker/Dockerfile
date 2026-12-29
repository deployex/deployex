# DeployEx in a container. It is built from the source in the build context, so it works
# on amd64 and arm64, and runs the applications it manages inside the same container.
# The erlang/elixir pair has to match devops/releases/otp-<OTP_LINE>/.tool-versions exactly:
# a hot upgrade refuses a release whose bundled ERTS version differs from the one this image
# runs, even a patch release of the same OTP line, see .github/workflows/pr-ci.yaml for the
# check that keeps the two in sync.
ARG BUILDER_IMAGE=hexpm/elixir:1.19.7-erlang-28.5.0.11-ubuntu-noble-20261214
# Not read by this Dockerfile's own build - only by releases.yaml, which greps it out to
# build the published image's OTP-29 variant: --build-arg BUILDER_IMAGE=<this>
# --build-arg OTP_LINE=29. Kept here, next to the OTP-28 default above, so both have one
# place to stay pinned to their matching devops/releases/otp-*/.tool-versions.
ARG BUILDER_IMAGE_OTP29=hexpm/elixir:1.20.5-erlang-29.2.1-ubuntu-noble-20261214
ARG RUNNER_IMAGE=ubuntu:24.04
ARG OTP_LINE=28

FROM ${BUILDER_IMAGE} AS builder
ARG OTP_LINE
# libsctp1 is not needed by DeployEx itself - it is here so erl's own SCTP probe, run once
# at VM boot, finds the library and stays silent. Without it, on OTP 29, that probe prints
# a diagnostic straight to stdout, and erlexec's c_src/Makefile captures the full stdout of
# an `erl -eval` call as its C++ compiler flags - that diagnostic's words then land on the
# g++ command line as bogus extra linker inputs and fail the build. OTP 28 does not probe
# this at boot, so only the OTP 29 build ever hit it. erlexec itself is not at fault and is
# not patched here; the GitHub-hosted runner the native (non-Docker) release build runs on
# already has libsctp1 preinstalled, which is why only this image's build failed.
RUN apt-get update -y && apt-get install -y build-essential git libcap-dev libsctp1 ca-certificates \
    && rm -rf /var/lib/apt/lists/*
WORKDIR /src
# erlexec ships a precompiled exec-port binary fetched from GitHub releases; it is built
# against whichever glibc GitHub's floating "ubuntu-latest" runner happened to have on the
# day erlexec cut that release, not against this image's. Force a source build instead, so
# exec-port always links against the same glibc this image (and the runner stage) ships.
ENV MIX_ENV=prod \
    REBUILD_ERLEXEC=1
RUN mix local.hex --force && mix local.rebar --force
COPY . .
RUN mix do deps.get + compile
RUN mix assets.deploy
RUN mix release
# REBUILD_ERLEXEC=1 above forces exec-port to build from source instead of fetching
# erlexec's precompiled binary, but nothing checked that it actually works until now - a
# GLIBC mismatch compiled fine and only broke at boot in production. This
# builder stage runs natively per target platform (linux/amd64, linux/arm64), the same
# one RUNNER_IMAGE ships for, so a failure here is the real failure an operator would hit.
RUN exec_port=$(find _build/prod/rel/deployex/lib/erlexec-*/priv/exec-port) \
    && ldd "$exec_port" \
    && ! ldd "$exec_port" | grep -q "not found" \
    && "$exec_port" --whoami
RUN mkdir /release && tar -xzf "$(ls -t _build/prod/deployex-*.tar.gz | head -1)" -C /release
# Certificates for the TLS distribution between DeployEx and the applications. They are
# made when the image is built, which is enough for a trial: mount real ones in production
RUN mkdir /certs && cd /certs && MIX_ENV=dev elixir /src/devops/scripts/certificates/otp-${OTP_LINE}/tls-distribution-certs

FROM ${RUNNER_IMAGE}
# postgresql-client is here for the applications' pre-commands, not for DeployEx itself: an
# Ecto app whose structure.sql migrations run through Ecto's Postgres structure dump/load
# shells out to psql, and pre-commands run inside this same container, see "Pre-commands" in
# README.md. python3 and nodejs are here for a monitored Python or Node.js application:
# unlike an Elixir or an Erlang release, which ships its own ERTS, neither has a runtime of
# its own, and `Foundation.Language.Python.start_command/3` and
# `Foundation.Language.Node.start_command/3` run them with whatever `python3`/`node` this
# image gives them.
RUN apt-get update -y && apt-get install -y libstdc++6 openssl libncurses6 libcap2 locales ca-certificates logrotate \
    postgresql-client python3 nodejs \
    && rm -rf /var/lib/apt/lists/* && sed -i '/en_US.UTF-8/s/^# //g' /etc/locale.gen && locale-gen
ENV LANG=en_US.UTF-8 LANGUAGE=en_US:en LC_ALL=en_US.UTF-8
# The applications are run as this user, never as root
RUN useradd --create-home --shell /bin/bash deployex \
    && mkdir -p /opt/deployex /var/lib/deployex /var/log/deployex /var/log/monitored-apps /certs /bucket \
    && chown -R deployex:deployex /opt/deployex /var/lib/deployex /var/log/deployex /var/log/monitored-apps /certs /bucket
COPY --from=builder --chown=deployex:deployex /release /opt/deployex
COPY --from=builder --chown=deployex:deployex /certs/ca.crt /certs/deployex.crt /certs/deployex.key /certs/
# The log files of the applications are rotated from the entrypoint, see logrotate.conf.
# It is not in /etc/deployex: a volume mounted there for deployex.yaml would hide it
COPY --chown=deployex:deployex devops/docker/logrotate.conf /opt/logrotate.conf
COPY --chown=deployex:deployex devops/docker/entrypoint.sh /opt/entrypoint.sh
USER deployex
# erlexec, which runs the applications, does not start without a shell to run them with,
# and a container sets none
ENV SHELL=/bin/bash \
    DEPLOYEX_CONFIG_YAML_PATH=/etc/deployex/deployex.yaml \
    DEPLOYEX_OTP_TLS_CERT_PATH=/certs
EXPOSE 5001
CMD ["/opt/entrypoint.sh"]
