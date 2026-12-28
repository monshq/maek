# List the tasks
default:
    @just --list

# Check types, lint and run the tests
test:
    mise exec -- blood check
    mise exec -- blood test
    mise exec -- blood lint

# Build dist/<target>: linux-x64 or linux-arm64
build target="linux-x64":
    ./scripts/build.sh {{target}}

# Deploy real images on a throwaway Ubuntu machine (needs Podman)
e2e:
    ./scripts/build.sh linux-{{ if arch() == "aarch64" { "arm64" } else { "x64" } }}
    ./test/e2e/run.sh

# Tasks for your own servers. Git ignores the directory.
import? 'local/justfile'
