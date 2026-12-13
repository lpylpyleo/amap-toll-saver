#!/usr/bin/env bash
set -euo pipefail

FLUTTER_TAG="3.44.1"
FLUTTER_FLAGS=(--no-version-check --suppress-analytics)

# 1. Align the preinstalled cloud Flutter SDK (/opt/flutter) with the version
#    pinned by pubspec.lock and app/.metadata (3.44.1 / Dart 3.12). Newer
#    Flutter versions (e.g. 3.50+) mutate pubspec.lock / app/analysis_options.yaml
#    and deprecate package:flutter/material.dart, causing `flutter analyze` to fail.
if [[ -d /opt/flutter/.git && -w /opt/flutter ]]; then
  if ! git -C /opt/flutter rev-parse --verify --quiet "refs/tags/${FLUTTER_TAG}" >/dev/null; then
    git -C /opt/flutter fetch --quiet --depth 1 origin "refs/tags/${FLUTTER_TAG}:refs/tags/${FLUTTER_TAG}" || true
  fi
  if git -C /opt/flutter rev-parse --verify --quiet "refs/tags/${FLUTTER_TAG}" >/dev/null; then
    target_rev="$(git -C /opt/flutter rev-parse "${FLUTTER_TAG}^{commit}")"
    current_rev="$(git -C /opt/flutter rev-parse HEAD)"
    if [[ "${current_rev}" != "${target_rev}" ]]; then
      git -C /opt/flutter checkout --quiet "${FLUTTER_TAG}"
    fi
  fi
fi

# 2. Ensure the Flutter tool and Dart SDK for the checked-out revision are ready.
flutter "${FLUTTER_FLAGS[@]}" --version

# 3. Resolve Dart/Flutter workspace dependencies against pubspec.lock.
#    Fall back to plain `pub get` only if running locally on a different SDK.
if ! flutter "${FLUTTER_FLAGS[@]}" pub get --enforce-lockfile; then
  echo "Warning: pub get --enforce-lockfile failed (likely a different local Flutter SDK); retrying without --enforce-lockfile." >&2
  flutter "${FLUTTER_FLAGS[@]}" pub get
fi

# 4. In cloud environments where Maven Central (repo.maven.apache.org) rate-limits
#    with HTTP 429, configure a Gradle init script to use Google's Maven Central
#    mirror so `flutter build apk` succeeds reliably.
configure_gradle_mirror() {
  local maven_probe_url="https://repo.maven.apache.org/maven2/org/jetbrains/kotlin/kotlin-stdlib/2.2.0/kotlin-stdlib-2.2.0.pom"
  local mirror_probe_url="https://maven-central.storage-download.googleapis.com/maven2/org/jetbrains/kotlin/kotlin-stdlib/2.2.0/kotlin-stdlib-2.2.0.pom"
  local mirror_status=""
  local maven_status=""

  if ! command -v curl >/dev/null 2>&1; then
    return 0
  fi

  mirror_status="$(curl -s -o /dev/null -w '%{http_code}' --max-time 5 -I "${mirror_probe_url}" || true)"
  if [[ "${mirror_status}" != "200" ]]; then
    return 0
  fi

  maven_status="$(curl -s -o /dev/null -w '%{http_code}' --max-time 5 -I "${maven_probe_url}" || true)"
  if [[ "${maven_status}" == "429" ]] || [[ -d /opt/flutter && -d /opt/android-sdk ]]; then
    mkdir -p "${HOME}/.gradle/init.d"
    cat > "${HOME}/.gradle/init.d/maven-central-mirror.gradle" <<'EOF'
def mirrorUrl = "https://maven-central.storage-download.googleapis.com/maven2"

def rewriteMavenCentral = { RepositoryHandler repos ->
    repos.all { ArtifactRepository repo ->
        if (repo instanceof MavenArtifactRepository) {
            def url = repo.url.toString()
            if (url.startsWith("https://repo.maven.apache.org/maven2") ||
                url.startsWith("https://repo1.maven.org/maven2")) {
                repo.setUrl(mirrorUrl)
            }
        }
    }
}

beforeSettings { settings ->
    rewriteMavenCentral(settings.pluginManagement.repositories)
    settings.pluginManagement.repositories.maven {
        name = "GoogleMavenCentralMirror"
        url = uri(mirrorUrl)
    }
    settings.pluginManagement.repositories.gradlePluginPortal()

    rewriteMavenCentral(settings.buildscript.repositories)
    rewriteMavenCentral(settings.dependencyResolutionManagement.repositories)
}

allprojects {
    rewriteMavenCentral(buildscript.repositories)
    rewriteMavenCentral(repositories)
}
EOF
  fi
}

configure_gradle_mirror
