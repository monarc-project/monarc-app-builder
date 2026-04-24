# Option A Architecture: MONARC Local + Docker

## Components

1. `monarc-local` launcher (Go binary)
2. Docker engine + compose plugin
3. Simplified MONARC release compose stack (`docker-compose.release.yml`)
4. Per-user data directory (`~/.monarc-local/data` or `%LOCALAPPDATA%\MonarcLocal\data`)
5. Release pipeline producing OS artifacts

## Launcher Responsibilities

1. `doctor`: check prerequisites and compose definition.
2. `up`: pull target release images and start stack.
3. `down`: stop stack.
4. `status`: show runtime status (`docker compose ps`).
5. `logs`: stream service logs.
6. `open`: open MONARC URL in browser.
7. `update`: pull new images, restart, then run migration command.
8. `backup`: create a tar.gz archive from local data folder.
9. `restore`: restore archive to local data folder.

## Update + Migration Flow

1. User triggers update from launcher UI/CLI.
2. Launcher pulls target image tags.
3. Launcher applies compose `up -d --remove-orphans`.
4. Launcher executes optional migration command:
   - default service: `monarc-frontoffice`
   - command supplied by release metadata or explicit launcher argument
5. Launcher reports success/failure with clear rollback instruction.

## Release Model

1. Tag MONARC release (`vX.Y.Z`).
2. CI builds launcher binaries:
   - `windows/amd64`
   - `darwin/amd64`
   - `darwin/arm64`
   - `linux/amd64`
3. CI packages each binary with release compose + env template.
4. Artifacts are attached to release.

## UX Migration from OVA

1. Provide one-page install guide:
   - install Docker
   - download launcher bundle
   - run `monarc-local up`
2. Keep old OVA available for one or two release cycles.
3. Include explicit backup-before-upgrade prompt.
