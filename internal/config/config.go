// Package config implements the strict, restart-only configuration contract.
package config

import (
	"bytes"
	"cmp"
	"crypto/sha256"
	"encoding/json/v2"
	"errors"
	"fmt"
	"io"
	"log/slog"
	"maps"
	"math"
	"net"
	"net/netip"
	"os"
	"path/filepath"
	"regexp"
	"slices"
	"strconv"
	"strings"

	"github.com/robfig/cron/v3"
	"go.yaml.in/yaml/v3"
)

// DatabaseFile is the SQLite file name inside the data directory.
const DatabaseFile = "data.sqlite"

const (
	maxTokenLength = 4096
	maxFileSize    = 1 << 20
	maxWorkers     = 32
)

// Config is the validated service configuration. Paths are absolute and
// symlink-resolved.
type Config struct {
	Server struct {
		Listen string // host or IP address, without a port
		Port   int
	}
	Auth struct{ TokenDigest [sha256.Size]byte }
	// Data is the directory holding DatabaseFile and the scan staging area.
	Data          string
	Media, Ignore []string
	Scan          struct {
		Cron      string
		OnStartup bool
	}
	Thumbnail struct {
		Path    string
		MaxSize int64
		Percent float64
	}
	Workers struct{ Probe, Thumbnail int }
	Log     struct {
		Level  slog.Level
		Format string
		File   string // empty selects stdout
	}
}

// Source describes where configuration comes from. Tests pass their own
// working directory and environment so they never touch process-wide state.
type Source struct {
	Path      string                      // selected file; empty when only defaults and variables apply
	Explicit  bool                        // chosen by --config or CONFIG_FILE
	WorkDir   string                      // base for all relative paths
	LookupEnv func(string) (string, bool) // os.LookupEnv in production; nil means no variables
	// Environ lists the environment as KEY=value entries (os.Environ() in
	// production). Only the names are used, to reject VVIDEO_* variables that
	// match no field; values always come from LookupEnv. Nil skips the check.
	Environ []string
}

type fieldKind int

const (
	stringField fieldKind = iota
	intField
	boolField
	numberField
	pathListField
)

var fields = map[string]fieldKind{
	"server.listen":      stringField,
	"server.port":        intField,
	"auth.token":         stringField,
	"data":               stringField,
	"media":              pathListField,
	"ignore":             pathListField,
	"scan.cron":          stringField,
	"scan.on_startup":    boolField,
	"thumbnail.path":     stringField,
	"thumbnail.max_size": stringField,
	"thumbnail.percent":  numberField,
	"workers.probe":      intField,
	"workers.thumbnail":  intField,
	"log.level":          stringField,
	"log.format":         stringField,
	"log.file":           stringField,
}

var sections = []string{"server", "auth", "scan", "thumbnail", "workers", "log"}

var defaults = map[string]string{
	"server.listen":      "0.0.0.0",
	"server.port":        "8080",
	"data":               "data",
	"ignore":             "[]",
	"scan.cron":          "0 */6 * * *",
	"scan.on_startup":    "true",
	"thumbnail.path":     "cache",
	"thumbnail.max_size": "30GB",
	"thumbnail.percent":  "10",
	"workers.probe":      "2",
	"workers.thumbnail":  "2",
	"log.level":          "info",
	"log.format":         "json",
	"log.file":           "",
}

var logLevels = map[string]slog.Level{"debug": slog.LevelDebug, "info": slog.LevelInfo, "warn": slog.LevelWarn, "error": slog.LevelError}

var errRequired = errors.New("required setting missing")

// fieldError reports an invalid setting by its dotted field path, such as
// "server.port: must be an integer between 1 and 65535".
type fieldError struct {
	field string
	err   error
}

func (e *fieldError) Error() string { return e.field + ": " + e.err.Error() }

func (e *fieldError) Unwrap() error { return e.err }

func invalid(field, message string) error {
	return &fieldError{field: field, err: errors.New(message)}
}

// settings holds raw values by dotted field name.
type settings map[string]string

// Load applies defaults, then the selected YAML file, then VVIDEO_* variables,
// and validates the result. An explicit file must exist; a missing implicit
// file leaves the defaults and variables, which must then supply every required
// setting. Errors name the file, field or variable involved but never echo
// values that may be secret.
func Load(src Source) (Config, error) {
	cwd, err := filepath.Abs(src.WorkDir)
	if err != nil {
		return Config{}, fmt.Errorf("resolve working directory: %w", err)
	}
	s := settings(maps.Clone(defaults))
	file, loaded := src.Path, false
	if file != "" || src.Explicit {
		if strings.TrimSpace(file) == "" {
			return Config{}, errors.New("configuration path is empty")
		}
		if !filepath.IsAbs(file) {
			file = filepath.Join(cwd, file)
		}
		if loaded, err = s.readFile(file, src.Explicit); err != nil {
			return Config{}, err
		}
	}
	if err = s.applyEnvironment(src); err != nil {
		return Config{}, err
	}
	c, err := s.decode(cwd)
	if err == nil {
		err = c.Validate()
	}
	if err != nil {
		if !loaded && errors.Is(err, errRequired) {
			missing := "no configuration file"
			if file != "" {
				missing += " at " + file
			}
			return Config{}, fmt.Errorf("%w (%s; pass --config <file> or set VVIDEO_* variables)", err, missing)
		}
		return Config{}, err
	}
	return c, nil
}

func (s settings) readFile(path string, explicit bool) (bool, error) {
	f, err := os.Open(path)
	if errors.Is(err, os.ErrNotExist) && !explicit {
		return false, nil
	}
	if err != nil {
		return false, err // *fs.PathError names the file
	}
	defer f.Close()
	data, err := io.ReadAll(io.LimitReader(f, maxFileSize+1))
	if err != nil {
		return false, err
	}
	if len(data) > maxFileSize {
		return false, fmt.Errorf("%s: file exceeds 1 MiB", path)
	}
	if err = s.readYAML(data); err != nil {
		return false, fmt.Errorf("%s: %w", path, err)
	}
	return true, nil
}

func (s settings) readYAML(data []byte) error {
	dec := yaml.NewDecoder(bytes.NewReader(data))
	var doc yaml.Node
	if err := dec.Decode(&doc); err != nil {
		if errors.Is(err, io.EOF) {
			return errors.New("file is empty")
		}
		// yaml includes the anchor name in this parse error, even in auth.token.
		if strings.HasPrefix(err.Error(), "yaml: unknown anchor '") {
			return errors.New("YAML aliases are not allowed")
		}
		return err
	}
	var extra yaml.Node
	if err := dec.Decode(&extra); !errors.Is(err, io.EOF) {
		return errors.New("must contain exactly one YAML document")
	}
	if len(doc.Content) != 1 || doc.Content[0].Kind != yaml.MappingNode {
		return errors.New("top level must be a mapping")
	}
	return s.readMap(doc.Content[0], "")
}

func (s settings) readMap(n *yaml.Node, prefix string) error {
	if n.Kind != yaml.MappingNode || n.Tag != "!!map" || n.Anchor != "" || n.Style&yaml.TaggedStyle != 0 {
		name := cmp.Or(prefix, "top level")
		return fmt.Errorf("line %d: %s: must be a mapping", n.Line, name)
	}
	seen := map[string]bool{}
	for i := 0; i < len(n.Content); i += 2 {
		k, v := n.Content[i], n.Content[i+1]
		if k.Kind != yaml.ScalarNode || k.Tag != "!!str" || k.Anchor != "" || k.Style&yaml.TaggedStyle != 0 || k.Value == "<<" {
			return fmt.Errorf("line %d: invalid key", k.Line)
		}
		if seen[k.Value] {
			return fmt.Errorf("line %d: duplicate key %q", k.Line, k.Value)
		}
		seen[k.Value] = true
		name := k.Value
		if prefix != "" {
			name = prefix + "." + name
		}
		if v.Kind == yaml.AliasNode || v.Anchor != "" || v.Style&yaml.TaggedStyle != 0 {
			return fmt.Errorf("line %d: %s: aliases, anchors and explicit tags are not allowed", v.Line, name)
		}
		kind, ok := fields[name]
		if !ok || strings.Contains(k.Value, ".") {
			if prefix == "" && slices.Contains(sections, name) {
				if err := s.readMap(v, name); err != nil {
					return err
				}
				continue
			}
			return fmt.Errorf("line %d: unknown field %q", k.Line, name)
		}
		value, err := scalar(name, kind, v)
		if err != nil {
			return err
		}
		s[name] = value
	}
	return nil
}

// scalar converts one YAML value to the raw string form shared with the
// environment. Path lists are normalized to their JSON environment form.
func scalar(name string, kind fieldKind, v *yaml.Node) (string, error) {
	switch kind {
	case pathListField:
		if v.Kind != yaml.SequenceNode || v.Tag != "!!seq" {
			return "", fmt.Errorf("line %d: %s: must be a list of strings", v.Line, name)
		}
		paths := make([]string, len(v.Content))
		for i, item := range v.Content {
			if item.Kind != yaml.ScalarNode || item.Tag != "!!str" || item.Anchor != "" || item.Style&yaml.TaggedStyle != 0 {
				return "", fmt.Errorf("line %d: %s[%d]: must be an untagged string without an anchor", item.Line, name, i)
			}
			paths[i] = item.Value
		}
		b, err := json.Marshal(paths)
		return string(b), err
	case boolField:
		if v.Kind != yaml.ScalarNode || v.Tag != "!!bool" {
			return "", fmt.Errorf("line %d: %s: must be a boolean", v.Line, name)
		}
		return strings.ToLower(v.Value), nil
	case intField:
		if v.Kind != yaml.ScalarNode || v.Tag != "!!int" {
			return "", fmt.Errorf("line %d: %s: must be an integer", v.Line, name)
		}
	case numberField:
		if v.Kind != yaml.ScalarNode || (v.Tag != "!!int" && v.Tag != "!!float") {
			return "", fmt.Errorf("line %d: %s: must be a number", v.Line, name)
		}
	default:
		if v.Kind != yaml.ScalarNode || v.Tag != "!!str" {
			return "", fmt.Errorf("line %d: %s: must be a string", v.Line, name)
		}
	}
	return v.Value, nil
}

// envName is the variable that overrides field, e.g. VVIDEO_WORKERS__PROBE.
func envName(field string) string {
	return "VVIDEO_" + strings.ToUpper(strings.ReplaceAll(field, ".", "__"))
}

func (s settings) applyEnvironment(src Source) error {
	for _, entry := range src.Environ {
		k, _, _ := strings.Cut(entry, "=")
		rest, ok := strings.CutPrefix(k, "VVIDEO_")
		if !ok {
			continue
		}
		name := strings.ToLower(strings.ReplaceAll(rest, "__", "."))
		if _, known := fields[name]; !known || k != envName(name) {
			return fmt.Errorf("unknown environment variable %s", k)
		}
	}
	if src.LookupEnv == nil {
		return nil
	}
	for name := range fields {
		if v, ok := src.LookupEnv(envName(name)); ok {
			s[name] = v
		}
	}
	return nil
}

func (s settings) path(name, cwd string) (string, error) {
	return resolvePath(name, s[name], cwd)
}

func resolvePath(name, v, cwd string) (string, error) {
	if strings.TrimSpace(v) == "" {
		return "", invalid(name, "must not be empty")
	}
	if !filepath.IsAbs(v) {
		v = filepath.Join(cwd, v)
	}
	p, err := Canonical(v)
	if err != nil {
		return "", &fieldError{field: name, err: err}
	}
	return p, nil
}

// pathList decodes a path list; an unset list without a default is empty.
func (s settings) pathList(name, cwd string) ([]string, error) {
	raw, ok := s[name]
	if !ok {
		return nil, nil
	}
	var list []string
	if !strings.HasPrefix(strings.TrimSpace(raw), "[") {
		return nil, invalid(name, "must be a JSON array of strings")
	}
	if err := json.Unmarshal([]byte(raw), &list); err != nil {
		if e, ok := errors.AsType[*json.SemanticError](err); ok && e.JSONPointer != "" {
			return nil, invalid(fmt.Sprintf("%s[%s]", name, e.JSONPointer.LastToken()), "must be a string")
		}
		return nil, invalid(name, "must be a JSON array of strings")
	}
	for i, path := range list {
		resolved, err := resolvePath(fmt.Sprintf("%s[%d]", name, i), path, cwd)
		if err != nil {
			return nil, err
		}
		list[i] = resolved
	}
	return list, nil
}

var workerRange = fmt.Sprintf("must be an integer between 1 and %d", maxWorkers)

type workerField struct {
	name string
	n    *int
}

// workers lists the worker-count settings of c.
func workers(c *Config) []workerField {
	return []workerField{
		{"workers.probe", &c.Workers.Probe},
		{"workers.thumbnail", &c.Workers.Thumbnail},
	}
}

func (s settings) worker(name string) (int, error) {
	n, err := strconv.Atoi(s[name])
	if err != nil {
		return 0, invalid(name, workerRange)
	}
	return n, nil
}

// decode converts the raw settings into a Config: numbers are parsed and paths
// made absolute and symlink-resolved. Range and consistency checks are left to
// Validate.
func (s settings) decode(cwd string) (Config, error) {
	var c Config
	var err error
	c.Server.Listen = s["server.listen"]
	if c.Server.Port, err = strconv.Atoi(s["server.port"]); err != nil {
		return Config{}, invalid("server.port", "must be an integer between 1 and 65535")
	}
	if token := s["auth.token"]; strings.TrimSpace(token) != "" {
		if len(token) > maxTokenLength || strings.ContainsFunc(token, func(r rune) bool { return r < '!' || r > '~' }) {
			return Config{}, invalid("auth.token", "must contain 1 to 4096 visible ASCII characters without whitespace")
		}
		c.Auth.TokenDigest = sha256.Sum256([]byte(token))
	}
	if c.Data, err = s.path("data", cwd); err != nil {
		return Config{}, err
	}
	if c.Thumbnail.Path, err = s.path("thumbnail.path", cwd); err != nil {
		return Config{}, err
	}
	for _, w := range workers(&c) {
		if *w.n, err = s.worker(w.name); err != nil {
			return Config{}, err
		}
	}
	if c.Thumbnail.Percent, err = strconv.ParseFloat(s["thumbnail.percent"], 64); err != nil {
		return Config{}, invalid("thumbnail.percent", "must be a number in [0, 100)")
	}
	if c.Thumbnail.MaxSize, err = ParseSize(s["thumbnail.max_size"]); err != nil {
		return Config{}, err
	}
	c.Scan.Cron = s["scan.cron"]
	startup := s["scan.on_startup"]
	if startup != "true" && startup != "false" {
		return Config{}, invalid("scan.on_startup", "must be true or false")
	}
	c.Scan.OnStartup = startup == "true"
	if c.Media, err = s.pathList("media", cwd); err != nil {
		return Config{}, err
	}
	if c.Ignore, err = s.pathList("ignore", cwd); err != nil {
		return Config{}, err
	}
	level, ok := logLevels[s["log.level"]]
	if !ok {
		return Config{}, invalid("log.level", "must be debug, info, warn or error")
	}
	c.Log.Level = level
	c.Log.Format = s["log.format"]
	if s["log.file"] != "" {
		if c.Log.File, err = s.path("log.file", cwd); err != nil {
			return Config{}, err
		}
	}
	return c, nil
}

// Validate reports the first setting that is out of range, missing or in
// conflict with another. It does not modify c.
func (c Config) Validate() error {
	if err := validateListen(c.Server.Listen); err != nil {
		return err
	}
	if c.Server.Port < 1 || c.Server.Port > 65535 {
		return invalid("server.port", "must be an integer between 1 and 65535")
	}
	if c.Auth.TokenDigest == [sha256.Size]byte{} {
		return &fieldError{field: "auth.token", err: errRequired}
	}
	if !filepath.IsAbs(c.Data) {
		return invalid("data", "must be an absolute path")
	}
	if !filepath.IsAbs(c.Thumbnail.Path) {
		return invalid("thumbnail.path", "must be an absolute path")
	}
	if info, err := os.Stat(c.Data); err == nil && !info.IsDir() {
		return &fieldError{field: "data", err: fmt.Errorf("%s must be a directory; the database is %s inside it", c.Data, DatabaseFile)}
	}
	for _, w := range workers(&c) {
		if *w.n <= 0 || *w.n > maxWorkers {
			return invalid(w.name, workerRange)
		}
	}
	if p := c.Thumbnail.Percent; math.IsNaN(p) || math.IsInf(p, 0) || p < 0 || p >= 100 {
		return invalid("thumbnail.percent", "must be a number in [0, 100)")
	}
	if c.Thumbnail.MaxSize < 1 {
		return invalid("thumbnail.max_size", "must be positive")
	}
	if c.Scan.Cron != "" {
		if _, err := ParseCron(c.Scan.Cron); err != nil {
			return &fieldError{field: "scan.cron", err: fmt.Errorf("must be a five-field cron expression with an optional CRON_TZ= prefix: %w", err)}
		}
	}
	if len(c.Media) == 0 {
		return &fieldError{field: "media", err: fmt.Errorf("%w (at least one root)", errRequired)}
	}
	if err := c.validateLog(); err != nil {
		return err
	}
	return c.validatePaths()
}

func (c Config) validateLog() error {
	if c.Log.Format != "json" && c.Log.Format != "text" {
		return invalid("log.format", "must be json or text")
	}
	if c.Log.File != "" {
		if !filepath.IsAbs(c.Log.File) {
			return invalid("log.file", "must be an absolute path")
		}
		if info, err := os.Stat(c.Log.File); err == nil && info.IsDir() {
			return &fieldError{field: "log.file", err: fmt.Errorf("%s is a directory", c.Log.File)}
		}
	}
	return nil
}

// validateListen accepts a host name or IP address; the port is server.port.
func validateListen(listen string) error {
	if strings.TrimSpace(listen) != listen || listen == "" {
		return invalid("server.listen", "must be a nonempty host or IP address")
	}
	// A colon can only belong to an IPv6 address; anything else carries a port.
	if !strings.Contains(listen, ":") {
		return nil
	}
	if _, err := netip.ParseAddr(listen); err != nil {
		return &fieldError{field: "server.listen", err: fmt.Errorf("%q must be a host or IP address without a port; set the port in server.port", listen)}
	}
	return nil
}

// Address is the host:port the service listens on.
func (c Config) Address() string {
	return net.JoinHostPort(c.Server.Listen, strconv.Itoa(c.Server.Port))
}

// Database is the SQLite file inside the data directory.
func (c Config) Database() string {
	return filepath.Join(c.Data, DatabaseFile)
}

// validatePaths keeps writable state out of the read-only media trees.
func (c Config) validatePaths() error {
	if Contains(c.Thumbnail.Path, c.Data) || Contains(c.Data, c.Thumbnail.Path) {
		return &fieldError{field: "thumbnail.path", err: fmt.Errorf("%s and data %s must not contain each other", c.Thumbnail.Path, c.Data)}
	}
	writable := map[string]string{"data": c.Data, "thumbnail.path": c.Thumbnail.Path}
	if c.Log.File != "" {
		writable["log.file"] = c.Log.File
	}
	for i, root := range c.Media {
		field := fmt.Sprintf("media[%d]", i)
		for _, other := range c.Media[:i] {
			if Contains(root, other) || Contains(other, root) {
				return &fieldError{field: field, err: fmt.Errorf("%s overlaps media root %s", root, other)}
			}
		}
		for name, path := range writable {
			if Contains(root, path) || Contains(path, root) {
				return &fieldError{field: name, err: fmt.Errorf("%s overlaps media root %s; writable data must stay outside media", path, root)}
			}
		}
	}
	for i, ignored := range c.Ignore {
		inside := slices.ContainsFunc(c.Media, func(root string) bool {
			return ignored != root && Contains(root, ignored)
		})
		if !inside {
			return &fieldError{field: fmt.Sprintf("ignore[%d]", i), err: fmt.Errorf("%s must be strictly inside a media root", ignored)}
		}
	}
	return nil
}

// StageDir is the disposable scan staging directory inside the data directory.
func StageDir(data string) string {
	return filepath.Join(data, ".scan-tmp")
}

var cronParser = cron.NewParser(cron.Minute | cron.Hour | cron.Dom | cron.Month | cron.Dow)

// ParseCron accepts five-field expressions with an optional CRON_TZ= prefix.
func ParseCron(s string) (cron.Schedule, error) {
	return cronParser.Parse(s)
}

var capacity = regexp.MustCompile(`^([0-9]+(?:\.[0-9]+)?)(MB|GB|MiB|GiB)$`)

var units = map[string]float64{"MB": 1e6, "GB": 1e9, "MiB": 1 << 20, "GiB": 1 << 30}

// ParseSize parses a thumbnail.max_size value such as "30GB" or "512MiB" into bytes.
func ParseSize(s string) (int64, error) {
	m := capacity.FindStringSubmatch(s)
	if m == nil {
		return 0, &fieldError{field: "thumbnail.max_size", err: fmt.Errorf("%q must be a number followed by MB, GB, MiB or GiB", s)}
	}
	n, err := strconv.ParseFloat(m[1], 64)
	v := n * units[m[2]]
	if err != nil || math.IsInf(v, 0) || v < 1 || v >= math.MaxInt64 {
		return 0, &fieldError{field: "thumbnail.max_size", err: fmt.Errorf("%q is outside the supported positive range", s)}
	}
	return int64(v), nil
}

// Canonical resolves symlinks in existing ancestors, including paths whose leaf
// does not exist yet. A broken symlink or access error is never treated as absent.
func Canonical(path string) (string, error) {
	p, err := filepath.Abs(path)
	if err != nil {
		return "", err
	}
	suffix := []string{}
	for {
		_, err = os.Lstat(p)
		if err == nil {
			p, err = filepath.EvalSymlinks(p)
			if err != nil {
				return "", err
			}
			break
		}
		if !errors.Is(err, os.ErrNotExist) {
			return "", err
		}
		parent := filepath.Dir(p)
		if parent == p {
			return "", err
		}
		suffix = append(suffix, filepath.Base(p))
		p = parent
	}
	for _, part := range slices.Backward(suffix) {
		p = filepath.Join(p, part)
	}
	return filepath.Clean(p), nil
}

// Contains reports whether path is root or lies inside it.
func Contains(root, path string) bool {
	r, err := filepath.Rel(root, path)
	return err == nil && r != ".." && !strings.HasPrefix(r, ".."+string(filepath.Separator)) && !filepath.IsAbs(r)
}

// IsIgnored reports whether path is, or lies inside, an ignored path.
func (c Config) IsIgnored(path string) bool {
	return slices.ContainsFunc(c.Ignore, func(p string) bool { return Contains(p, path) })
}
