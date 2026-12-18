package main

import (
	"bytes"
	"context"
	"errors"
	"io"
	"os"
	"os/exec"
	"path"
	"regexp"
	"strconv"
	"strings"
	"time"
)

// The operator selects a local socket. Never honor a user-selected Docker
// context, DOCKER_HOST or a network endpoint from a request.
type dockerCLI struct {
	executable string
	endpoint   string
}

func localDocker(endpoint string) dockerCLI {
	cli := "/usr/bin/docker"
	if _, err := os.Stat(cli); os.IsNotExist(err) {
		cli = "/usr/local/bin/docker"
	}
	return dockerCLI{cli, endpoint}
}

func (d dockerCLI) run(ctx context.Context, timeout time.Duration, in io.Reader, out io.Writer, args ...string) error {
	socket, ok := strings.CutPrefix(d.endpoint, "unix://")
	if !ok || !path.IsAbs(socket) || path.Clean(socket) != socket || socket == "/" || strings.ContainsRune(socket, 0) {
		return errInvalid
	}
	ctx, cancel := context.WithTimeout(ctx, timeout)
	defer cancel()
	cmd := exec.CommandContext(ctx, d.executable, append([]string{"--host", d.endpoint}, args...)...)
	cmd.Env = []string{"PATH=/usr/bin:/bin:/usr/local/bin", "LC_ALL=C"}
	cmd.Stdin, cmd.Stdout = in, out
	cmd.WaitDelay = 2 * time.Second
	err := cmd.Run()
	if err == nil || errors.Is(err, errTooLarge) {
		return err
	}
	var exit *exec.ExitError
	if errors.As(err, &exit) {
		switch exit.ExitCode() {
		case 71:
			return errExists
		case 72:
			return errNotFound
		case 73:
			return errDenied
		case 74:
			return errConflict
		}
	}
	return errUnavailable
}

type dockerListing struct{ b bytes.Buffer }

func (l *dockerListing) Write(data []byte) (int, error) {
	if l.b.Len()+len(data) > maxEntries*512 {
		return 0, errTooLarge
	}
	return l.b.Write(data)
}

var (
	containerID   = regexp.MustCompile(`^[a-f0-9]{64}$`)
	containerName = regexp.MustCompile(`^[a-zA-Z0-9][a-zA-Z0-9_.-]*$`)
)

func dockerRoots(ctx context.Context, endpoint string) ([]Root, error) {
	return localDocker(endpoint).roots(ctx)
}

func (d dockerCLI) roots(ctx context.Context) ([]Root, error) {
	var output dockerListing
	err := d.run(ctx, 15*time.Second, nil, &output, "ps", "--filter", "status=running", "--no-trunc", "--format", "{{.ID}}\t{{.Names}}")
	if err != nil {
		return nil, err
	}
	roots := []Root{}
	for row := range strings.Lines(output.b.String()) {
		id, name, ok := strings.Cut(strings.TrimSuffix(row, "\n"), "\t")
		if !ok || !containerID.MatchString(id) || !validPart(name) || !containerName.MatchString(name) {
			return nil, errUnavailable
		}
		if len(roots) == maxEntries {
			return nil, errTooLarge
		}
		roots = append(roots, Root{ID: "docker:" + id, Name: name, Kind: "docker"})
	}
	return roots, nil
}

// The shell receives only a fixed script. File names (including whitespace,
// quotes and newlines) are separate argv elements. Never request --user=root.
func (d dockerCLI) execute(ctx context.Context, id string, in io.Reader, out io.Writer, script string, argv ...string) error {
	if !containerID.MatchString(id) {
		return errInvalid
	}
	args := []string{"exec", "--workdir", "/"}
	if in != nil {
		args = append(args, "-i")
	}
	args = append(args, id, "/bin/sh", "-c", dockerChecks+script, "explorer-files")
	timeout := 5 * time.Minute
	if script == dockerListFiles {
		timeout = 15 * time.Second
	}
	return d.run(ctx, timeout, in, out, append(args, argv...)...)
}

func containerPath(parts []string, allowRoot bool) (string, error) {
	if !validPath(parts) || (!allowRoot && len(parts) == 0) {
		return "", errInvalid
	}
	if len(parts) > 0 {
		switch parts[0] {
		case "proc", "dev", "sys":
			return "", errDenied
		}
	}
	return "/" + strings.Join(parts, "/"), nil
}

const dockerChecks = `
set -eu
umask 077
check_dir() {
    rest=${1#/}
    dir=
    while [ -n "$rest" ]; do
        dir=$dir/${rest%%/*}
        [ ! -L "$dir" ] || exit 73
        [ -d "$dir" ] || exit 72
        [ "$rest" != "${rest#*/}" ] || break
        rest=${rest#*/}
    done
}
check_item() {
    check_dir "${1%/*}"
    [ ! -L "$1" ] || exit 73
    [ -e "$1" ] || exit 72
    [ -d "$1" ] || [ -f "$1" ] || exit 73
}
`

const dockerListFiles = `
check_dir "$1"
cd "$1" || exit 73
[ -r . ] && [ -x . ] || exit 73
for name in .[!.]* ..?* *; do
    if [ -L "$name" ]; then kind=link
    elif [ -d "$name" ]; then kind=folder
    elif [ -f "$name" ]; then kind=file
    elif [ -e "$name" ]; then kind=other
    else continue
    fi
    printf '%s\000%s\000' "$kind" "$name"
done
`

func dockerList(ctx context.Context, endpoint, id string, parts []string) ([]Entry, error) {
	return localDocker(endpoint).list(ctx, id, parts)
}

func (d dockerCLI) list(ctx context.Context, id string, parts []string) ([]Entry, error) {
	dir, err := containerPath(parts, true)
	if err != nil {
		return nil, err
	}
	var output dockerListing
	if err := d.execute(ctx, id, nil, &output, dockerListFiles, dir); err != nil {
		return nil, err
	}
	entries := []Entry{}
	remaining := output.b.String()
	for remaining != "" {
		kind, tail, ok := strings.Cut(remaining, "\x00")
		name, rest, terminated := strings.Cut(tail, "\x00")
		if !ok || !terminated || !validPart(name) ||
			(kind != "folder" && kind != "file" && kind != "link" && kind != "other") {
			return nil, errUnavailable
		}
		if len(entries) == maxEntries {
			return nil, errTooLarge
		}
		entries = append(entries, Entry{Name: name, Kind: kind})
		remaining = rest
	}
	return entries, nil
}

const dockerReadFile = `
check_item "$1"
[ -f "$1" ] && [ -r "$1" ] || exit 73
cat "$1"
`

func dockerRead(ctx context.Context, endpoint, id string, parts []string, out io.Writer) error {
	return localDocker(endpoint).read(ctx, id, parts, out)
}

func (d dockerCLI) read(ctx context.Context, id string, parts []string, out io.Writer) error {
	file, err := containerPath(parts, false)
	if err != nil {
		return err
	}
	return d.execute(ctx, id, nil, out, dockerReadFile, file)
}

const dockerChanges = `
check_free() {
    check_dir "${1%/*}"
    [ ! -e "$1" ] && [ ! -L "$1" ] || exit 71
}
check_mounts() {
    if [ -d /proc/self ]; then
        [ -r /proc/self/mountinfo ] || exit 73
        while read -r id parent device root mount rest; do
            mount=$(printf '%b.' "$mount")
            case "${mount%.}" in "$1"|"$1"/*) exit 73;; esac
        done < /proc/self/mountinfo
    fi
}
stage() {
    work=$(mktemp -d "${1%/*}/.explorer-XXXXXXXXXX")
    trap 'rm -rf "$work"' EXIT
}
publish_new() {
    check_free "$2"
    mv -nT "$1" "$2"
    [ ! -e "$1" ] || exit 71
}
`

const dockerWriteFile = dockerChanges + `
if [ "$3" = true ]; then
    check_item "$1"
    check_mounts "$1"
    [ -f "$1" ] && [ -w "$1" ] || exit 73
    stage "$1"
    cp -p "$1" "$work/file"
    chmod u-s,g-s "$work/file"
else
    check_free "$1"
    stage "$1"
fi
cat > "$work/file"
[ "$(wc -c < "$work/file")" -eq "$2" ] || exit 74
if [ "$3" = true ]; then
    check_item "$1"
    [ -f "$1" ] && [ -w "$1" ] || exit 73
    mv -fT "$work/file" "$1"
else
    publish_new "$work/file" "$1"
fi
`

const dockerTransfer = dockerChanges + `
check_item "$1"
check_mounts "$1"
check_free "$2"
if [ "$3" = move ]; then
    publish_new "$1" "$2"
else
    if [ -d "$1" ]; then
        [ "$4" = true ] || exit 74
        unusual=$(find "$1" ! -type d ! -type f -print -quit) || exit 73
        [ -z "$unusual" ] || exit 73
    fi
    stage "$2"
    cp -RP "$1" "$work/item"
    publish_new "$work/item" "$2"
fi
`

const dockerDelete = dockerChanges + `
check_item "$1"
check_mounts "$1"
if [ -d "$1" ]; then
    if [ "$2" = true ]; then rm -r "$1"; else rmdir "$1" || exit 74; fi
else
    rm "$1"
fi
`

func dockerMutate(ctx context.Context, endpoint, id string, req Request, body io.Reader) error {
	return localDocker(endpoint).mutate(ctx, id, req, body)
}

func (d dockerCLI) mutate(ctx context.Context, id string, req Request, body io.Reader) error {
	source, err := containerPath(req.Path, false)
	if err != nil {
		return err
	}
	switch req.Op {
	case "write":
		if req.Size < 0 || body == nil {
			return errInvalid
		}
		return d.execute(ctx, id, body, nil, dockerWriteFile, source, strconv.FormatInt(req.Size, 10), strconv.FormatBool(req.Replace))
	case "mkdir":
		return d.execute(ctx, id, nil, nil, dockerChanges+"check_free \"$1\"\nmkdir \"$1\"\n", source)
	case "move", "copy":
		target, err := containerPath(req.To, false)
		if err != nil {
			return err
		}
		if source == target || strings.HasPrefix(target, source+"/") {
			return errInvalid
		}
		return d.execute(ctx, id, nil, nil, dockerTransfer, source, target, req.Op, strconv.FormatBool(req.Recursive))
	case "delete":
		return d.execute(ctx, id, nil, nil, dockerDelete, source, strconv.FormatBool(req.Recursive))
	default:
		return errInvalid
	}
}
