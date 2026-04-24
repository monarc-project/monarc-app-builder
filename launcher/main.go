package main

import (
	"archive/tar"
	"compress/gzip"
	"errors"
	"flag"
	"fmt"
	"io"
	"os"
	"os/exec"
	"path/filepath"
	"runtime"
	"strings"
	"time"
)

const (
	defaultProjectName = "monarc-local"
	defaultComposeRel  = "compose/docker-compose.release.yml"
	placeholderVersion = "vX.Y.Z"
)

type manager struct {
	projectName     string
	dataDir         string
	backupDir       string
	composeFile     string
	composeOverride string
	envFile         string
}

func main() {
	mgr, err := newManager()
	if err != nil {
		exitf("failed to initialize launcher: %v", err)
	}

	if len(os.Args) < 2 {
		usage()
		return
	}

	switch os.Args[1] {
	case "help", "--help", "-h":
		usage()
	case "doctor":
		must(mgr.doctor())
	case "status":
		must(mgr.compose(nil, "ps"))
	case "up":
		must(mgr.cmdUp(os.Args[2:]))
	case "down":
		must(mgr.compose(nil, "down", "--remove-orphans"))
	case "update":
		must(mgr.cmdUpdate(os.Args[2:]))
	case "logs":
		must(mgr.cmdLogs(os.Args[2:]))
	case "open":
		must(mgr.cmdOpen(os.Args[2:]))
	case "backup":
		must(mgr.cmdBackup(os.Args[2:]))
	case "restore":
		must(mgr.cmdRestore(os.Args[2:]))
	default:
		exitf("unknown command %q", os.Args[1])
	}
}

func usage() {
	fmt.Println(`monarc-local - Docker launcher for MONARC Local

Commands:
  help                 Show this help
  doctor               Validate docker, compose, and configuration
  status               Show stack status
  up                   Pull and start stack
  down                 Stop stack
  update               Pull target version, restart stack, run migrations
  logs                 Show compose logs
  open                 Open MONARC URL in browser
  backup               Create tar.gz backup from local data directory
  restore              Restore data directory from backup tar.gz

Examples:
  monarc-local doctor
  monarc-local up --version v1.2.3
  monarc-local update --fo-version v1.2.4 --stats-version v1.2.4 --migrate-cmd "php bin/console doctrine:migrations:migrate --no-interaction"
  monarc-local logs --follow --service monarc-frontoffice
  monarc-local open
  monarc-local backup
  monarc-local restore --input /path/to/monarc-backup-20260319-121530.tar.gz
`)
}

func newManager() (*manager, error) {
	root, data, backup, err := paths()
	if err != nil {
		return nil, err
	}
	composeFile := os.Getenv("MONARC_COMPOSE_FILE")
	if composeFile == "" {
		composeFile = findComposeFile(root)
	}
	envFile := os.Getenv("MONARC_ENV_FILE")
	if envFile == "" {
		candidates := []string{
			filepath.Join(filepath.Dir(composeFile), ".env"),
			filepath.Join(".", "compose", ".env"),
			filepath.Join(root, "compose", ".env"),
		}
		for _, candidate := range candidates {
			if _, statErr := os.Stat(candidate); statErr == nil {
				envFile = candidate
				break
			}
		}
	}
	var composeOverride string
	if runtime.GOOS == "windows" {
		candidate := filepath.Join(filepath.Dir(composeFile), "docker-compose.windows.yml")
		if _, statErr := os.Stat(candidate); statErr == nil {
			composeOverride = candidate
		}
	}

	return &manager{
		projectName:     defaultProjectName,
		dataDir:         data,
		backupDir:       backup,
		composeFile:     composeFile,
		composeOverride: composeOverride,
		envFile:         envFile,
	}, nil
}

func (m *manager) doctor() error {
	if _, err := exec.LookPath("docker"); err != nil {
		return errors.New("docker was not found in PATH")
	}
	if err := run("docker", "info"); err != nil {
		return fmt.Errorf("docker daemon check failed: %w", err)
	}
	if err := run("docker", "compose", "version"); err != nil {
		return fmt.Errorf("docker compose plugin check failed: %w", err)
	}
	if _, err := os.Stat(m.composeFile); err != nil {
		return fmt.Errorf("compose file not found at %s: %w", m.composeFile, err)
	}
	fmt.Printf("doctor ok\ncompose: %s\ndata: %s\nbackups: %s\n", m.composeFile, m.dataDir, m.backupDir)
	if m.envFile != "" {
		fmt.Printf("env: %s\n", m.envFile)
	}
	return nil
}

func (m *manager) cmdUp(args []string) error {
	fs := flag.NewFlagSet("up", flag.ContinueOnError)
	version := fs.String("version", "", "MONARC release image tag for both FrontOffice and stats")
	foVersion := fs.String("fo-version", "", "FrontOffice release image tag")
	statsVersion := fs.String("stats-version", "", "stats-service release image tag")
	if err := fs.Parse(args); err != nil {
		return err
	}
	if err := ensureDir(m.dataDir); err != nil {
		return err
	}
	if err := ensureDir(m.backupDir); err != nil {
		return err
	}
	env := buildReleaseEnv(*version, *foVersion, *statsVersion)
	if err := m.validateImageVersions(env); err != nil {
		return err
	}
	if err := m.compose(env, "pull"); err != nil {
		return err
	}
	return m.compose(env, "up", "-d", "--remove-orphans")
}

func (m *manager) cmdUpdate(args []string) error {
	fs := flag.NewFlagSet("update", flag.ContinueOnError)
	version := fs.String("version", "", "MONARC release image tag for both FrontOffice and stats")
	foVersion := fs.String("fo-version", "", "FrontOffice release image tag")
	statsVersion := fs.String("stats-version", "", "stats-service release image tag")
	migrateCmd := fs.String("migrate-cmd", "", "command run inside migration service after update")
	migrateService := fs.String("migrate-service", "monarc-frontoffice", "service name for migration command")
	if err := fs.Parse(args); err != nil {
		return err
	}

	env := buildReleaseEnv(*version, *foVersion, *statsVersion)
	if err := m.validateImageVersions(env); err != nil {
		return err
	}
	if err := m.compose(env, "pull"); err != nil {
		return err
	}
	if err := m.compose(env, "up", "-d", "--remove-orphans"); err != nil {
		return err
	}
	if *migrateCmd != "" {
		return m.compose(env, "exec", "-T", *migrateService, "sh", "-lc", *migrateCmd)
	}
	return nil
}

func (m *manager) cmdLogs(args []string) error {
	fs := flag.NewFlagSet("logs", flag.ContinueOnError)
	service := fs.String("service", "", "optional service name")
	follow := fs.Bool("follow", false, "follow logs output")
	tail := fs.String("tail", "200", "number of log lines")
	if err := fs.Parse(args); err != nil {
		return err
	}
	cmdArgs := []string{"logs", "--tail", *tail}
	if *follow {
		cmdArgs = append(cmdArgs, "-f")
	}
	if *service != "" {
		cmdArgs = append(cmdArgs, *service)
	}
	return m.compose(nil, cmdArgs...)
}

func (m *manager) cmdOpen(args []string) error {
	fs := flag.NewFlagSet("open", flag.ContinueOnError)
	url := fs.String("url", defaultOpenURL(), "URL to open in browser")
	if err := fs.Parse(args); err != nil {
		return err
	}
	return openURL(*url)
}

func (m *manager) cmdBackup(args []string) error {
	fs := flag.NewFlagSet("backup", flag.ContinueOnError)
	output := fs.String("output", "", "output tar.gz file path")
	stop := fs.Bool("stop", true, "stop stack during backup for consistency")
	if err := fs.Parse(args); err != nil {
		return err
	}
	if err := ensureDir(m.dataDir); err != nil {
		return err
	}
	if err := ensureDir(m.backupDir); err != nil {
		return err
	}
	out := *output
	if out == "" {
		out = filepath.Join(m.backupDir, fmt.Sprintf("monarc-backup-%s.tar.gz", time.Now().Format("20060102-150405")))
	}

	if *stop {
		_ = m.compose(nil, "down", "--remove-orphans")
	}
	if err := tarGzDir(m.dataDir, out); err != nil {
		return err
	}
	if *stop {
		_ = m.compose(nil, "up", "-d")
	}
	fmt.Printf("backup created: %s\n", out)
	return nil
}

func (m *manager) cmdRestore(args []string) error {
	fs := flag.NewFlagSet("restore", flag.ContinueOnError)
	input := fs.String("input", "", "input tar.gz backup file path")
	wipe := fs.Bool("wipe", true, "delete existing data before restore")
	if err := fs.Parse(args); err != nil {
		return err
	}
	if *input == "" {
		return errors.New("restore requires --input")
	}
	if err := ensureDir(m.dataDir); err != nil {
		return err
	}

	_ = m.compose(nil, "down", "--remove-orphans")
	if *wipe {
		if err := wipeDir(m.dataDir); err != nil {
			return err
		}
	}
	if err := untarGz(*input, m.dataDir); err != nil {
		return err
	}
	if err := m.compose(nil, "up", "-d"); err != nil {
		return err
	}
	fmt.Printf("restore completed from: %s\n", *input)
	return nil
}

func (m *manager) compose(extraEnv map[string]string, args ...string) error {
	cmdArgs := []string{"compose", "-p", m.projectName, "-f", m.composeFile}
	if m.composeOverride != "" {
		cmdArgs = append(cmdArgs, "-f", m.composeOverride)
	}
	if m.envFile != "" {
		cmdArgs = append(cmdArgs, "--env-file", m.envFile)
	}
	cmdArgs = append(cmdArgs, args...)
	cmd := exec.Command("docker", cmdArgs...)
	cmd.Stdout = os.Stdout
	cmd.Stderr = os.Stderr
	cmd.Stdin = os.Stdin

	env := append([]string{}, os.Environ()...)
	env = append(env, fmt.Sprintf("MONARC_DATA_DIR=%s", m.dataDir))
	for k, v := range extraEnv {
		env = append(env, fmt.Sprintf("%s=%s", k, v))
	}
	cmd.Env = env
	return cmd.Run()
}

func (m *manager) validateImageVersions(extraEnv map[string]string) error {
	fileEnv, err := loadEnvFile(m.envFile)
	if err != nil {
		return err
	}

	foVersion := firstNonEmpty(extraEnv["MONARC_FO_VERSION"], fileEnv["MONARC_FO_VERSION"])
	statsVersion := firstNonEmpty(extraEnv["MONARC_STATS_VERSION"], fileEnv["MONARC_STATS_VERSION"])
	if foVersion != placeholderVersion && statsVersion != placeholderVersion {
		return nil
	}

	envPath := m.envFile
	if envPath == "" {
		envPath = ".env"
	}
	return fmt.Errorf(
		"invalid image version placeholder %q detected; update MONARC_FO_VERSION and MONARC_STATS_VERSION in %s or pass --version/--fo-version/--stats-version with a real tag",
		placeholderVersion,
		envPath,
	)
}

func loadEnvFile(path string) (map[string]string, error) {
	values := map[string]string{}
	if path == "" {
		return values, nil
	}

	data, err := os.ReadFile(path)
	if err != nil {
		if errors.Is(err, os.ErrNotExist) {
			return values, nil
		}
		return nil, fmt.Errorf("failed to read env file %s: %w", path, err)
	}

	for _, line := range strings.Split(string(data), "\n") {
		trimmed := strings.TrimSpace(line)
		if trimmed == "" || strings.HasPrefix(trimmed, "#") {
			continue
		}
		key, value, ok := strings.Cut(trimmed, "=")
		if !ok {
			continue
		}
		values[strings.TrimSpace(key)] = strings.TrimSpace(value)
	}
	return values, nil
}

func paths() (root, data, backup string, err error) {
	var base string
	if runtime.GOOS == "windows" {
		base = os.Getenv("LOCALAPPDATA")
		if base == "" {
			return "", "", "", errors.New("LOCALAPPDATA is not set")
		}
		base = filepath.Join(base, "MonarcLocal")
	} else {
		home, homeErr := os.UserHomeDir()
		if homeErr != nil {
			return "", "", "", homeErr
		}
		base = filepath.Join(home, ".monarc-local")
	}
	root = base
	data = filepath.Join(root, "data")
	backup = filepath.Join(root, "backups")
	return root, data, backup, nil
}

func findComposeFile(root string) string {
	candidates := []string{
		filepath.Join(mustExeDir(), defaultComposeRel),
		filepath.Join(".", defaultComposeRel),
		filepath.Join(root, defaultComposeRel),
		filepath.Join(mustExeDir(), "compose/monarc-local.compose.yml"),
		filepath.Join(".", "compose/monarc-local.compose.yml"),
		filepath.Join(root, "compose/monarc-local.compose.yml"),
	}
	for _, c := range candidates {
		if _, err := os.Stat(c); err == nil {
			return c
		}
	}
	return candidates[0]
}

func firstNonEmpty(values ...string) string {
	for _, value := range values {
		if value != "" {
			return value
		}
	}
	return ""
}

func mustExeDir() string {
	exe, err := os.Executable()
	if err != nil {
		return "."
	}
	return filepath.Dir(exe)
}

func run(name string, args ...string) error {
	cmd := exec.Command(name, args...)
	cmd.Stdout = os.Stdout
	cmd.Stderr = os.Stderr
	cmd.Stdin = os.Stdin
	return cmd.Run()
}

func defaultOpenURL() string {
	if explicitURL := os.Getenv("MONARC_URL"); explicitURL != "" {
		return explicitURL
	}
	scheme := os.Getenv("MONARC_URL_SCHEME")
	if scheme == "" {
		scheme = "http"
	}
	port := os.Getenv("MONARC_PORT")
	if port == "" {
		port = "8443"
	}
	return scheme + "://localhost:" + port
}

func openURL(url string) error {
	var cmd *exec.Cmd
	switch runtime.GOOS {
	case "darwin":
		cmd = exec.Command("open", url)
	case "windows":
		cmd = exec.Command("rundll32", "url.dll,FileProtocolHandler", url)
	default:
		cmd = exec.Command("xdg-open", url)
	}
	cmd.Stdout = os.Stdout
	cmd.Stderr = os.Stderr
	return cmd.Run()
}

func buildReleaseEnv(version, foVersion, statsVersion string) map[string]string {
	env := map[string]string{}
	if version != "" {
		env["MONARC_FO_VERSION"] = version
		env["MONARC_STATS_VERSION"] = version
	}
	if foVersion != "" {
		env["MONARC_FO_VERSION"] = foVersion
	}
	if statsVersion != "" {
		env["MONARC_STATS_VERSION"] = statsVersion
	}
	return env
}

func tarGzDir(srcDir, outFile string) error {
	srcDir = filepath.Clean(srcDir)
	out, err := os.Create(outFile)
	if err != nil {
		return err
	}
	defer out.Close()

	gw := gzip.NewWriter(out)
	defer gw.Close()

	tw := tar.NewWriter(gw)
	defer tw.Close()

	return filepath.Walk(srcDir, func(path string, info os.FileInfo, walkErr error) error {
		if walkErr != nil {
			return walkErr
		}
		if path == srcDir {
			return nil
		}
		rel, err := filepath.Rel(srcDir, path)
		if err != nil {
			return err
		}
		rel = filepath.ToSlash(rel)

		hdr, err := tar.FileInfoHeader(info, "")
		if err != nil {
			return err
		}
		hdr.Name = rel
		if err := tw.WriteHeader(hdr); err != nil {
			return err
		}
		if info.IsDir() {
			return nil
		}
		f, err := os.Open(path)
		if err != nil {
			return err
		}
		_, copyErr := io.Copy(tw, f)
		closeErr := f.Close()
		if copyErr != nil {
			return copyErr
		}
		return closeErr
	})
}

func untarGz(inFile, dstDir string) error {
	f, err := os.Open(inFile)
	if err != nil {
		return err
	}
	defer f.Close()

	gr, err := gzip.NewReader(f)
	if err != nil {
		return err
	}
	defer gr.Close()

	tr := tar.NewReader(gr)
	for {
		hdr, err := tr.Next()
		if errors.Is(err, io.EOF) {
			return nil
		}
		if err != nil {
			return err
		}
		cleanName := filepath.Clean(hdr.Name)
		if filepath.IsAbs(cleanName) || cleanName == ".." || strings.HasPrefix(cleanName, ".."+string(os.PathSeparator)) {
			return fmt.Errorf("invalid path in archive: %s", hdr.Name)
		}

		target := filepath.Join(dstDir, cleanName)
		switch hdr.Typeflag {
		case tar.TypeDir:
			if err := os.MkdirAll(target, os.FileMode(hdr.Mode)); err != nil {
				return err
			}
		case tar.TypeReg:
			if err := os.MkdirAll(filepath.Dir(target), 0o755); err != nil {
				return err
			}
			out, err := os.OpenFile(target, os.O_CREATE|os.O_WRONLY|os.O_TRUNC, os.FileMode(hdr.Mode))
			if err != nil {
				return err
			}
			if _, err := io.Copy(out, tr); err != nil {
				out.Close()
				return err
			}
			if err := out.Close(); err != nil {
				return err
			}
		default:
			return fmt.Errorf("unsupported archive entry %s with type %d", hdr.Name, hdr.Typeflag)
		}
	}
}

func ensureDir(path string) error {
	return os.MkdirAll(path, 0o755)
}

func wipeDir(path string) error {
	entries, err := os.ReadDir(path)
	if err != nil {
		return err
	}
	for _, e := range entries {
		if err := os.RemoveAll(filepath.Join(path, e.Name())); err != nil {
			return err
		}
	}
	return nil
}

func must(err error) {
	if err != nil {
		exitf("%v", err)
	}
}

func exitf(format string, args ...any) {
	fmt.Fprintf(os.Stderr, "error: "+format+"\n", args...)
	os.Exit(1)
}
