package main

import (
	"bytes"
	"encoding/json"
	"os"
	"path/filepath"
	"strings"
	"syscall"
	"testing"
)

type testResponse struct {
	Version      int
	OK, Writable bool
	Error        string
	Roots        []Root
	Guests       []Guest
	Warnings     []string
	Entries      []Entry
}

func exchange(t *testing.T, cfg settings, req Request, body []byte, wantError string) (testResponse, []byte) {
	t.Helper()
	req.Version = protocolVersion
	if req.Op != "roots" && req.Root == "" {
		req.Root = "host"
	}
	header, err := json.Marshal(req)
	if err != nil {
		t.Fatal(err)
	}
	var output bytes.Buffer
	err = serve(cfg, bytes.NewReader(append(append(header, '\n'), body...)), &output)
	head, data, found := bytes.Cut(output.Bytes(), []byte{'\n'})
	var resp testResponse
	if !found || json.Unmarshal(head, &resp) != nil || resp.Version != 1 ||
		resp.Error != wantError || resp.OK != (wantError == "") || resp.OK != (err == nil) {
		t.Fatalf("%s: expected error %q, got %s (%v)", header, wantError, head, err)
	}
	if len(data) > 0 && (req.Op != "read" || !resp.OK) {
		t.Fatal("unexpected response bytes")
	}
	return resp, data
}

func TestReadOnly(t *testing.T) {
	t.Setenv("WSL_DISTRO_NAME", "Ubuntu")
	cfg := settings{root: t.TempDir()}
	resp, _ := exchange(t, cfg, Request{Op: "roots"}, nil, "")
	if resp.Writable || len(resp.Roots) != 1 || resp.Roots[0] != (Root{"host", "WSL 2 · Ubuntu · " + cfg.root, "host"}) ||
		resp.Guests == nil || resp.Warnings == nil {
		t.Fatalf("unexpected inventory: %+v", resp)
	}
	for _, op := range []string{"write", "delete", "mkdir", "move", "copy"} {
		req := Request{Op: op, Path: []string{"source"}}
		if op == "move" || op == "copy" {
			req.To = []string{"target"}
		}
		exchange(t, cfg, req, nil, "denied")
	}
	resp, _ = exchange(t, cfg, Request{Op: "list"}, nil, "")
	if resp.Entries == nil || len(resp.Entries) != 0 {
		t.Fatal("expected entries:[]")
	}
}

func TestBinaryTransferAndReplacement(t *testing.T) {
	cfg := settings{root: t.TempDir(), write: true}
	data := bytes.Repeat([]byte{0, 255, 0, '\n', 'x'}, 32000)
	file := []string{"notes 📁.bin"}
	put := Request{Op: "write", Path: file, Size: int64(len(data))}
	exchange(t, cfg, put, data, "")
	exchange(t, cfg, put, data, "exists")
	resp, _ := exchange(t, cfg, Request{Op: "list"}, nil, "")
	if len(resp.Entries) != 1 || resp.Entries[0].Kind != "file" || resp.Entries[0].Size == nil || *resp.Entries[0].Size != int64(len(data)) {
		t.Fatalf("unexpected files: %+v", resp)
	}
	put.Replace = true
	exchange(t, cfg, put, data[:len(data)-1], "invalid")
	exchange(t, cfg, put, append(data, 1), "invalid")
	put.Size = 0
	exchange(t, cfg, put, data, "invalid")
	get := Request{Op: "read", Path: file}
	if _, got := exchange(t, cfg, get, nil, ""); !bytes.Equal(got, data) {
		t.Fatal("incomplete writes changed the file")
	}
	exchange(t, cfg, put, nil, "")
	if _, got := exchange(t, cfg, get, nil, ""); len(got) != 0 {
		t.Fatal("failed to truncate to empty file")
	}
	exchange(t, cfg, Request{Op: "delete", Path: file}, nil, "")
	exchange(t, cfg, get, nil, "notFound")
	resp, _ = exchange(t, cfg, Request{Op: "list"}, nil, "")
	if len(resp.Entries) != 0 {
		t.Fatal("staging files leaked")
	}
}

func TestHostTree(t *testing.T) {
	cfg := settings{root: t.TempDir(), write: true}
	src, dst := []string{"a"}, []string{"b"}
	exchange(t, cfg, Request{Op: "mkdir", Path: src}, nil, "")
	exchange(t, cfg, Request{Op: "mkdir", Path: []string{"a", "nested"}}, nil, "")
	file := []string{"a", "nested", "x"}
	exchange(t, cfg, Request{Op: "write", Path: file, Size: 4}, []byte("data"), "")
	exchange(t, cfg, Request{Op: "delete", Path: src}, nil, "conflict")
	exchange(t, cfg, Request{Op: "copy", Path: src, To: dst}, nil, "invalid")
	exchange(t, cfg, Request{Op: "copy", Path: src, To: []string{"a", "b"}, Recursive: true}, nil, "conflict")
	exchange(t, cfg, Request{Op: "copy", Path: src, To: dst, Recursive: true}, nil, "")
	exchange(t, cfg, Request{Op: "move", Path: src, To: dst}, nil, "exists")
	exchange(t, cfg, Request{Op: "move", Path: src, To: []string{"c"}}, nil, "")
	exchange(t, cfg, Request{Op: "delete", Path: []string{"c"}, Recursive: true}, nil, "")
	copy := []string{"b", "nested", "x"}
	newFile := []string{"target"}
	exchange(t, cfg, Request{Op: "copy", Path: copy, To: newFile}, nil, "")
	exchange(t, cfg, Request{Op: "move", Path: copy, To: newFile}, nil, "exists")
	exchange(t, cfg, Request{Op: "move", Path: copy, To: []string{"moved"}}, nil, "")
	exchange(t, cfg, Request{Op: "read", Path: copy}, nil, "notFound")
	if _, got := exchange(t, cfg, Request{Op: "read", Path: newFile}, nil, ""); string(got) != "data" {
		t.Fatal("copy was not independent")
	}
}

func TestNoDirectoryClobber(t *testing.T) {
	cfg := settings{root: t.TempDir(), write: true}
	a, b := []string{"source"}, []string{"empty"}
	exchange(t, cfg, Request{Op: "mkdir", Path: a}, nil, "")
	exchange(t, cfg, Request{Op: "write", Path: []string{"source", "example"}}, nil, "")
	exchange(t, cfg, Request{Op: "mkdir", Path: b}, nil, "")
	dest := filepath.Join(cfg.root, "empty")
	before, err := os.Stat(dest)
	if err != nil {
		t.Fatal(err)
	}
	exchange(t, cfg, Request{Op: "copy", Path: a, To: b, Recursive: true}, nil, "exists")
	exchange(t, cfg, Request{Op: "move", Path: a, To: b}, nil, "exists")
	if after, err := os.Stat(dest); err != nil || !os.SameFile(before, after) {
		t.Fatal("empty directory replaced")
	}
	if resp, _ := exchange(t, cfg, Request{Op: "list", Path: b}, nil, ""); len(resp.Entries) != 0 {
		t.Fatal("empty directory modified")
	}
}

func TestFilesystemReadOnlyDirectory(t *testing.T) {
	if os.Geteuid() == 0 {
		t.Skip("root bypasses mode bits")
	}
	cfg := settings{root: t.TempDir(), write: true}
	src := []string{"read-only", "existing"}
	exchange(t, cfg, Request{Op: "mkdir", Path: src[:1]}, nil, "")
	exchange(t, cfg, Request{Op: "write", Path: src}, nil, "")
	dir := filepath.Join(cfg.root, src[0])
	if err := os.Chmod(dir, 0555); err != nil {
		t.Fatal(err)
	}
	defer os.Chmod(dir, 0755)
	exchange(t, cfg, Request{Op: "write", Path: src, Replace: true}, nil, "denied")
	exchange(t, cfg, Request{Op: "write", Path: []string{src[0], "new"}}, nil, "denied")
	exchange(t, cfg, Request{Op: "move", Path: src, To: []string{"moved"}}, nil, "denied")
	exchange(t, cfg, Request{Op: "read", Path: []string{"moved"}}, nil, "notFound")
	exchange(t, cfg, Request{Op: "read", Path: src}, nil, "")
}

func TestHostBoundary(t *testing.T) {
	cfg := settings{root: t.TempDir(), write: true}
	for _, root := range []string{"/dev", "/sys/devices", "/proc", "/tmp/../proc"} {
		exchange(t, settings{root: root}, Request{Op: "roots"}, nil, "denied")
	}
	for _, part := range []string{"", "/tmp", "..", ".", "a/b", "\x00", strings.Repeat("x", 256)} {
		exchange(t, cfg, Request{Op: "mkdir", Path: []string{part}}, nil, "invalid")
		exchange(t, cfg, Request{Op: "move", Path: []string{"x"}, To: []string{part}}, nil, "invalid")
	}
	exchange(t, cfg, Request{Op: "delete", Recursive: true}, nil, "invalid")
	exchange(t, cfg, Request{Op: "list", Root: "docker:" + strings.Repeat("1", 64)}, nil, "invalid")
	outside := t.TempDir()
	if err := os.Symlink(outside, filepath.Join(cfg.root, "link")); err != nil {
		t.Fatal(err)
	}
	if err := syscall.Mkfifo(filepath.Join(cfg.root, "pipe"), 0600); err != nil {
		t.Fatal(err)
	}
	for _, path := range [][]string{{"link"}, {"link", "outside"}, {"pipe"}} {
		exchange(t, cfg, Request{Op: "read", Path: path}, nil, "denied")
		exchange(t, cfg, Request{Op: "write", Path: path, Replace: true}, nil, "denied")
	}
	exchange(t, cfg, Request{Op: "mkdir", Path: []string{"link", "outside"}}, nil, "denied")
	if entries, err := os.ReadDir(outside); err != nil || len(entries) > 0 {
		t.Fatal("escaped configured root")
	}
}

func TestBadHeaders(t *testing.T) {
	cfg := settings{root: t.TempDir(), write: true}
	for _, input := range []string{
		"{\"version\":1,\"op\":\"roots\"}",
		"{\"version\":2,\"op\":\"roots\"}\n",
		"{\"version\":1,\"op\":\"roots\",\"extra\":true}\n",
		"{\"version\":1,\"op\":\"roots\"}{}\n",
		strings.Repeat(" ", maxHeader) + "{}\n",
	} {
		var out bytes.Buffer
		if serve(cfg, strings.NewReader(input), &out) == nil || out.String() != "{\"error\":\"invalid\",\"ok\":false,\"version\":1}\n" {
			t.Fatalf("unexpected response: %q", out.String())
		}
	}
}
