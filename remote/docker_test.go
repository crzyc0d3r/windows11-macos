package main

import (
	"bytes"
	"context"
	"os"
	"path/filepath"
	"slices"
	"strings"
	"testing"
)

const dockerTestID = "a9dbabcde123ef45a9dbabcde123ef45a9dbabcde123ef45a9dbabcde123ef45"

// Exercise the actual container scripts on local temporary files, never the
// daemon. Only the fake binary accepts a path outside the production CLI list.
func fakeDocker(t *testing.T) (dockerCLI, []string) {
	t.Helper()
	dir, err := filepath.EvalSymlinks(t.TempDir())
	if err != nil {
		t.Fatal(err)
	}
	binary := filepath.Join(dir, "docker")
	fake := `#!/bin/sh
set -eu
[ "$1" = --host ] && [ "$2" = unix:///test.sock ] || exit 98
[ -z "${DOCKER_HOST:-}${DOCKER_CONTEXT:-}" ] || exit 98
shift 2
id=` + dockerTestID + `
if [ "$1" = ps ]; then
    [ "$2" = --filter ] && [ "$3" = status=running ] && [ "$4" = --no-trunc ] || exit 98
    printf '%s\tapi-1\n' "$id"
    exit
fi
[ "$1" = exec ] && [ "$2" = --workdir ] && [ "$3" = / ] || exit 98
shift 3
if [ "$1" = -i ]; then shift; fi
[ "$1" = "$id" ] && [ "$2" = /bin/sh ] && [ "$3" = -c ] || exit 98
shift 3
case "$3" in "${0%/*}"/*) ;; *) exit 98;; esac
script=$1
shift
# Linux mv -T prevents a destination directory from consuming the source.
# The macOS test host lacks this option. Simulate it in the fixture only.
if [ "$(uname)" = Darwin ]; then
    script='mv() {
        [ ! -d "$3" ] || exit 73
        command mv "${1%T}" "$2" "$3"
    }
    '"$script"
fi
exec /bin/sh -c "$script" "$@"
`
	if err := os.WriteFile(binary, []byte(fake), 0700); err != nil {
		t.Fatal(err)
	}
	return dockerCLI{binary, "unix:///test.sock"}, strings.Split(strings.TrimPrefix(dir, "/"), "/")
}

func TestDockerScope(t *testing.T) {
	t.Setenv("DOCKER_HOST", "tcp://invalid")
	t.Setenv("DOCKER_CONTEXT", "invalid")
	d, parts := fakeDocker(t)
	roots, err := d.roots(t.Context())
	if err != nil || !slices.Equal(roots, []Root{{ID: "docker:" + dockerTestID, Name: "api-1", Kind: "docker"}}) {
		t.Fatalf("unexpected roots %v %v", roots, err)
	}
	for _, endpoint := range []string{"tcp://invalid", "unix://relative", "unix:///var/../test.sock", ""} {
		bad := d
		bad.endpoint = endpoint
		if _, err := bad.roots(t.Context()); err != errInvalid {
			t.Fatalf("endpoint %q: %v", endpoint, err)
		}
	}
	for _, id := range []string{"--privileged", "api-1", dockerTestID + "z", strings.Repeat("g", 64)} {
		if _, err := d.list(t.Context(), id, parts); err != errInvalid {
			t.Fatalf("id %q: %v", id, err)
		}
	}
	for _, p := range [][]string{nil, {".."}, {"bad/name"}, {"proc", "self"}, {"dev", "null"}, {"sys"}} {
		if err := d.mutate(t.Context(), dockerTestID, Request{Op: "delete", Path: p, Recursive: true}, nil); err != errInvalid && err != errDenied {
			t.Fatalf("path %v: %v", p, err)
		}
	}
	cancelled, cancel := context.WithCancel(t.Context())
	cancel()
	if _, err := d.roots(cancelled); err != errUnavailable {
		t.Fatalf("cancelled: %v", err)
	}
}

func TestDockerFileOperations(t *testing.T) {
	d, base := fakeDocker(t)
	p := func(names ...string) []string { return slices.Concat(base, names) }
	mutate := func(r Request, body []byte, want error) {
		t.Helper()
		if err := d.mutate(t.Context(), dockerTestID, r, bytes.NewReader(body)); err != want {
			t.Fatalf("%s got %v want %v", r.Op, err, want)
		}
	}

	name := "- a'b\n$(echo nope)*"
	folder, file := p("my docs"), p("my docs", name)
	data := []byte{0, 1, 2, 0, 255, 10}
	mutate(Request{Op: "mkdir", Path: folder}, nil, nil)
	r := Request{Op: "write", Path: file, Size: int64(len(data))}
	mutate(r, data, nil)
	mutate(r, data, errExists)
	r.Replace = true
	mutate(r, data[:2], errConflict)
	entries, err := d.list(t.Context(), dockerTestID, folder)
	if err != nil || !slices.Equal(entries, []Entry{{Name: name, Kind: "file"}}) {
		t.Fatalf("staged files leaked or name damaged: %v %v", entries, err)
	}
	var out bytes.Buffer
	if err := d.read(t.Context(), dockerTestID, file, &out); err != nil || !bytes.Equal(out.Bytes(), data) {
		t.Fatalf("read after interrupted edit: %v %v", out.Bytes(), err)
	}
	mutate(r, []byte("hello!"), nil)
	mutate(Request{Op: "copy", Path: folder, To: p("my docs", "child"), Recursive: true}, nil, errInvalid)
	mutate(Request{Op: "copy", Path: folder, To: p("backup")}, nil, errConflict)
	mutate(Request{Op: "copy", Path: folder, To: p("backup"), Recursive: true}, nil, nil)
	mutate(Request{Op: "move", Path: p("backup", name), To: file}, nil, errExists)
	mutate(Request{Op: "move", Path: p("backup", name), To: p("moved")}, nil, nil)
	out.Reset()
	if err := d.read(t.Context(), dockerTestID, p("moved"), &out); err != nil || out.String() != "hello!" {
		t.Fatalf("moved copy: %q %v", out.String(), err)
	}
	mutate(Request{Op: "delete", Path: folder}, nil, errConflict)
	mutate(Request{Op: "delete", Path: folder, Recursive: true}, nil, nil)
	mutate(Request{Op: "delete", Path: p("backup")}, nil, nil)
	mutate(Request{Op: "delete", Path: p("moved")}, nil, nil)
	mutate(Request{Op: "write", Path: p(".empty")}, nil, nil)
	out.Reset()
	if err := d.read(t.Context(), dockerTestID, p(".empty"), &out); err != nil || out.Len() != 0 {
		t.Fatalf("empty file: %q %v", out.String(), err)
	}
}

func TestDockerLinkProtection(t *testing.T) {
	d, base := fakeDocker(t)
	link := append(base, "alias")
	if err := os.Symlink(filepath.Dir(d.executable), filepath.Join(filepath.Dir(d.executable), "alias")); err != nil {
		t.Fatal(err)
	}
	if _, err := d.list(t.Context(), dockerTestID, link); err != errDenied {
		t.Fatalf("link listing: %v", err)
	}
	if err := d.read(t.Context(), dockerTestID, append(link, "docker"), &bytes.Buffer{}); err != errDenied {
		t.Fatalf("link parent: %v", err)
	}
	if err := d.mutate(t.Context(), dockerTestID, Request{Op: "write", Path: link, Replace: true}, bytes.NewReader(nil)); err != errDenied {
		t.Fatalf("link edit: %v", err)
	}
}
