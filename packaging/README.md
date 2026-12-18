# FPP packaging

`FalconChristmas/drogon` is a fork of drogonframework/drogon that gives FPP a
newer drogon than Debian 13's 1.9.0 (FPP 11's web front door needs the async
stream responses of 1.9.2+). The `fpp` branch is an upstream release tag plus
this directory and `.github/workflows/build-deb.yml`, which builds
`libdrogon1t64`, `libdrogon-dev`, `libtrantor1` and `libtrantor-dev` for amd64,
arm64 and armhf (ARMv6, from a Raspberry Pi OS root) and publishes them into
`FalconChristmas/fpp-apt`'s `pool/fpp11` component, which only FPP 11's
installer lists.

To move to a newer upstream release: rebase the `fpp` branch onto its tag (and
its trantor submodule), push, and the workflow publishes the new version.

Locally: `docker run --rm -v $PWD:/src:ro -v $PWD/out:/out debian:trixie
bash -c 'cp -a /src /build && /build/packaging/build-debs.sh --out /out'`.
