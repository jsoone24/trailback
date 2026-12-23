# Build image for the Linux packages. They are built on Ubuntu 22.04 (glibc 2.35) so one set of packages
# runs on 22.04 and everything newer. Usage, from the repository root:
#   docker build -t trailback-build -f windows-app/docker/ubuntu2204.Dockerfile windows-app/docker
#   docker run --rm -v "$PWD":/src -w /src/windows-app trailback-build \
#       bash -c 'npm ci && scripts/linux-core.sh && APPIMAGE_EXTRACT_AND_RUN=1 npx tauri build'
FROM ubuntu:22.04
ENV DEBIAN_FRONTEND=noninteractive
RUN apt-get update -qq && apt-get install -y -qq curl ca-certificates git build-essential pkg-config xz-utils file patchelf rpm \
    squashfs-tools xdg-utils cmake libwebkit2gtk-4.1-dev libgtk-3-dev librsvg2-dev libayatana-appindicator3-dev libssl-dev \
    libsqlite3-dev libcurl4-openssl-dev libxml2-dev libtesseract4 libturbojpeg libde265-dev tesseract-ocr-kor tesseract-ocr-eng \
    binutils libc6-dev libstdc++-11-dev libncurses-dev libedit-dev libz3-dev libpython3-dev unzip tzdata gnupg2 zlib1g-dev python3 \
    && rm -rf /var/lib/apt/lists/*
# libheif-dev stays out on purpose: the core builds against libheif 1.17.6 made by scripts/build-libheif.sh.
RUN curl -fsSL https://download.swift.org/swift-6.3.3-release/ubuntu2204/swift-6.3.3-RELEASE/swift-6.3.3-RELEASE-ubuntu22.04.tar.gz \
    | tar -xz -C /opt && mv /opt/swift-6.3.3-RELEASE-ubuntu22.04 /opt/swift
RUN curl -fsSL https://nodejs.org/dist/v20.18.1/node-v20.18.1-linux-x64.tar.xz | tar -xJ -C /opt && mv /opt/node-v20.18.1-linux-x64 /opt/node
RUN curl -fsSL https://sh.rustup.rs | sh -s -- -y --profile minimal
ENV PATH=/opt/swift/usr/bin:/opt/node/bin:/root/.cargo/bin:$PATH
