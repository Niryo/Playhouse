FROM swift:6.4.3-resolute@sha256:e0f67c4120502628d4ced5058df25d334332e21501ae1a0797fd0c0a96486e79

RUN apt-get update && apt-get install -y --no-install-recommends \
        dbus-x11 gh git libgtk-4-dev libjavascriptcoregtk-6.0-dev libvte-2.91-gtk4-dev libwebkitgtk-6.0-dev libpoppler-glib-dev gstreamer1.0-libav libgtk-4-media-gstreamer libsqlite3-dev pkg-config \
        python3 python3-pil util-linux xauth xvfb \
    && rm -rf /var/lib/apt/lists/*

RUN apt-get update && apt-get install -y --no-install-recommends \
        at-spi2-core dpkg-dev gir1.2-atspi-2.0 libssl-dev openbox python3-gi x11-utils xclip xdotool \
        libcanberra-dev libcanberra-pulse pulseaudio pulseaudio-utils sound-theme-freedesktop \
    && rm -rf /var/lib/apt/lists/*

# The Electron runner's Node and the libraries Electron loads; its app and runtime come from the host.
RUN apt-get update && apt-get install -y --no-install-recommends \
        nodejs libgtk-3-0t64 libnss3 libasound2t64 \
    && rm -rf /var/lib/apt/lists/*
