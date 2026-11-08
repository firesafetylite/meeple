# Builds and tests Meeple's core on Linux. This is the whole port's foundation: if this doesn't pass,
# nothing above it matters.
#
#   docker build -f linux/Dockerfile -t meeple-linux .
#   docker run --rm meeple-linux
#
# The image runs the 468 core tests, so a red build here is a real answer rather than a hopeful one.
FROM swift:6.0-jammy

# Swift on Linux ships Foundation, but not the GTK/Adwaita stack the UI will eventually need. Those are
# installed in the UI image, not this one, so the core stays fast to rebuild.
RUN apt-get update && apt-get install -y --no-install-recommends \
        libcurl4-openssl-dev \
    && rm -rf /var/lib/apt/lists/*

WORKDIR /src

# Copy the manifest first so dependency resolution is cached across source changes.
COPY Package.swift.linux /src/Package.swift
COPY Package.resolved /src/Package.resolved.orig

# The core and its tests. No Sources/Meeple (AppKit) and no Sources/MeepleUI (SwiftUI): neither can build
# here, and neither is needed for the core.
COPY Sources/MeepleCore /src/Sources/MeepleCore
COPY Tests/MeepleCoreTests /src/Tests/MeepleCoreTests

# Resolve against the same dependency versions the Mac build uses, so a Linux-only pin can't drift in.
RUN if [ -f /src/Package.resolved.orig ]; then \
      python3 - <<'PY'
import json
d = json.load(open('/src/Package.resolved.orig'))
keep = [p for p in d.get('pins', []) if p.get('identity', '') in ('swift-sdk', 'swift-system')]
d['pins'] = keep
json.dump(d, open('/src/Package.resolved', 'w'), indent=2)
PY
    fi

RUN swift build 2>&1 | tail -40

CMD ["swift", "test", "--parallel"]
