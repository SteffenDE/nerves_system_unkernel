# Build environment for unkernel's kernel and SDK (scripts/unkernel.sh
# docker-build). It mirrors unkernel's release workflow: Ubuntu 24.04,
# clang 22 from apt.llvm.org, Zig 0.16 and Node 24 with pnpm.
FROM ubuntu:24.04

ARG ZIG_VERSION=0.16.0
ARG ZIG_SHA256=70e49664a74374b48b51e6f3fdfbf437f6395d42509050588bd49abe52ba3d00
ARG NODE_VERSION=24.22.3
ARG NODE_SHA256=4f2b175a6d53a5c617a80dba2676238a0688cef28c6da4eba35c7d844e66fcfb

RUN apt-get update -q && \
    apt-get install -y -q --no-install-recommends ca-certificates curl gnupg && \
    install -d -m 0755 /etc/apt/keyrings && \
    curl -fsSL https://apt.llvm.org/llvm-snapshot.gpg.key > /etc/apt/keyrings/apt.llvm.org.asc && \
    echo "deb [signed-by=/etc/apt/keyrings/apt.llvm.org.asc] http://apt.llvm.org/noble/ llvm-toolchain-noble-22 main" \
      > /etc/apt/sources.list.d/llvm-22.list && \
    apt-get update -q && \
    apt-get install -y -q --no-install-recommends \
      clang-22 lld-22 llvm-22 cmake ninja-build flex bison bc m4 e2fsprogs patch meson pkg-config \
      build-essential python3 git xz-utils zstd bzip2 perl rsync file && \
    rm -rf /var/lib/apt/lists/*

ENV PATH=/usr/lib/llvm-22/bin:/opt/zig:/opt/node/bin:$PATH

RUN curl -fsSLo /tmp/zig.tar.xz "https://ziglang.org/download/${ZIG_VERSION}/zig-x86_64-linux-${ZIG_VERSION}.tar.xz" && \
    echo "${ZIG_SHA256}  /tmp/zig.tar.xz" | sha256sum -c - && \
    mkdir -p /opt/zig && tar -xJf /tmp/zig.tar.xz -C /opt/zig --strip-components=1 && rm /tmp/zig.tar.xz && \
    curl -fsSLo /tmp/node.tar.xz "https://nodejs.org/dist/v${NODE_VERSION}/node-v${NODE_VERSION}-linux-x64.tar.xz" && \
    echo "${NODE_SHA256}  /tmp/node.tar.xz" | sha256sum -c - && \
    mkdir -p /opt/node && tar -xJf /tmp/node.tar.xz -C /opt/node --strip-components=1 && rm /tmp/node.tar.xz && \
    corepack enable --install-directory /opt/node/bin
