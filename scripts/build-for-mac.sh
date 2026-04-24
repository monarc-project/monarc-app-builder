# macOS usage (from repo root)

# 0) Build binaries + packaged compose files
make build

# 1) Choose binary
# Apple Silicon (M1/M2/M3):
BIN=./dist/darwin-arm64/monarc-local
# Intel Mac:
# BIN=./dist/darwin-amd64/monarc-local

# 2) Check prerequisites
MONARC_COMPOSE_FILE=./compose/docker-compose.stage.yml MONARC_ENV_FILE=./compose/.env $BIN doctor

# 3) Start stage stack
MONARC_COMPOSE_FILE=./compose/docker-compose.stage.yml MONARC_ENV_FILE=./compose/.env $BIN up --version stage

# 4) Open app and view logs
$BIN open
MONARC_COMPOSE_FILE=./compose/docker-compose.stage.yml MONARC_ENV_FILE=./compose/.env $BIN logs --service monarc-frontoffice --follow

# 5) Stop
MONARC_COMPOSE_FILE=./compose/docker-compose.stage.yml MONARC_ENV_FILE=./compose/.env $BIN down
