// explorer-files handles a single OpenSSH subsystem request as the signed-in
// user. It opens no listener, accepts no commands and never elevates privileges.
package main

import (
	"bufio"
	"bytes"
	"context"
	"encoding/json"
	"flag"
	"io"
	"os"
	"path/filepath"
	"strings"
	"time"
	"unicode/utf8"
)

type settings struct {
	root, docker            string
	write, libvirt, proxmox bool
}

func main() {
	var cfg settings
	flag.StringVar(&cfg.root, "root", "", "absolute directory to serve (required)")
	flag.BoolVar(&cfg.write, "write", false, "allow file changes as the SSH user")
	flag.StringVar(&cfg.docker, "docker", "", "opt in to running containers on a local unix:/// socket")
	flag.BoolVar(&cfg.libvirt, "libvirt", false, "show local libvirt guests")
	flag.BoolVar(&cfg.proxmox, "proxmox", false, "show local Proxmox guests")
	flag.Parse()
	if flag.NArg() != 0 || !filepath.IsAbs(cfg.root) ||
		(cfg.docker != "" && !strings.HasPrefix(cfg.docker, "unix:///")) {
		flag.Usage()
		os.Exit(2)
	}
	if serve(cfg, os.Stdin, os.Stdout) != nil {
		os.Exit(1)
	}
}

func serve(cfg settings, in io.Reader, out io.Writer) error {
	reply := stream{out: out}
	r := bufio.NewReaderSize(in, maxHeader)
	req, err := request(r, cfg.write)
	if err == nil {
		err = cfg.dispatch(req, r, &reply)
	}
	if err != nil {
		// Appending JSON to a partial download would corrupt the file.
		// Signal that failure solely by the SSH exit status.
		if !reply.started {
			_ = reply.send(map[string]any{"error": errorCode(err)})
		}
		return err
	}
	if !reply.started {
		return reply.send(nil)
	}
	return nil
}

func request(r *bufio.Reader, writable bool) (Request, error) {
	var req Request
	header, err := r.ReadSlice('\n')
	if err != nil || !utf8.Valid(header) || !json.Valid(header) {
		return req, errInvalid
	}
	decoder := json.NewDecoder(bytes.NewReader(header))
	decoder.DisallowUnknownFields()
	if decoder.Decode(&req) != nil {
		return req, errInvalid
	}
	return req, req.validate(writable)
}

type stream struct {
	out     io.Writer
	started bool
}

func (s *stream) send(fields map[string]any) error {
	if fields == nil {
		fields = make(map[string]any)
	}
	fields["version"] = protocolVersion
	fields["ok"] = fields["error"] == nil
	b, err := json.Marshal(fields)
	if err != nil || len(b)+1 > maxResponse {
		return errTooLarge
	}
	s.started = true
	_, err = s.out.Write(append(b, '\n'))
	return err
}

// A read only commits to success after opening the file. Empty files get
// their header when dispatch returns.
func (s *stream) Write(p []byte) (int, error) {
	if !s.started {
		if err := s.send(nil); err != nil {
			return 0, err
		}
	}
	return s.out.Write(p)
}

type uploadBody struct {
	r         *bufio.Reader
	remaining int64
}

// Reject short or overlong uploads before the final chunk can be published.
func (u *uploadBody) Read(p []byte) (int, error) {
	if u.remaining == 0 {
		return 0, io.EOF
	}
	if int64(len(p)) > u.remaining {
		p = p[:u.remaining]
	}
	n, err := u.r.Read(p)
	u.remaining -= int64(n)
	if u.remaining == 0 {
		if _, err := u.r.ReadByte(); err != io.EOF {
			return 0, errInvalid
		}
	} else if err == io.EOF {
		return 0, errInvalid
	}
	return n, err
}

func (cfg settings) dispatch(req Request, input *bufio.Reader, reply *stream) error {
	ctx, cancel := context.WithTimeout(context.Background(), 2*time.Hour)
	defer cancel()
	// Check the configured path, including aliases for kernel interfaces,
	// before exposing either inventory or operations.
	if !allowedRoot(cfg.root) {
		return errDenied
	}
	path, err := filepath.EvalSymlinks(cfg.root)
	if err != nil {
		return err
	}
	if !allowedRoot(path) {
		return errDenied
	}
	if req.Op == "roots" {
		root, err := os.OpenRoot(path)
		if err != nil {
			return err
		}
		root.Close()
		roots := []Root{{ID: "host", Name: hostName(cfg.root), Kind: "host"}}
		guests, warnings := guestInventory(ctx, cfg.libvirt, cfg.proxmox)
		if cfg.docker != "" {
			containers, err := dockerRoots(ctx, cfg.docker)
			if err != nil {
				warnings = append(warnings, "Docker is unavailable for this account.")
			} else {
				roots = append(roots, containers...)
			}
		}
		if guests == nil {
			guests = []Guest{}
		}
		if warnings == nil {
			warnings = []string{}
		}
		return reply.send(map[string]any{"writable": cfg.write, "roots": roots, "guests": guests, "warnings": warnings})
	}

	body := &uploadBody{r: input, remaining: req.Size}
	if req.Op == "write" && req.Size == 0 {
		if _, err := input.ReadByte(); err != io.EOF {
			return errInvalid
		}
	}
	if req.Root == "host" {
		root, err := os.OpenRoot(path)
		if err != nil {
			return err
		}
		defer root.Close()
		return host(root, req, body, reply)
	}
	id, ok := strings.CutPrefix(req.Root, "docker:")
	if !ok || cfg.docker == "" || len(id) != 64 || strings.Trim(id, "0123456789abcdef") != "" {
		return errInvalid
	}
	containers, err := dockerRoots(ctx, cfg.docker)
	if err != nil {
		return err
	}
	for _, container := range containers {
		if container.ID != req.Root {
			continue
		}
		switch req.Op {
		case "read":
			return dockerRead(ctx, cfg.docker, id, req.Path, reply)
		case "list":
			entries, err := dockerList(ctx, cfg.docker, id, req.Path)
			if err != nil {
				return err
			}
			return reply.entries(entries)
		default:
			return dockerMutate(ctx, cfg.docker, id, req, body)
		}
	}
	return errNotFound
}

func (s *stream) entries(entries []Entry) error {
	if entries == nil {
		entries = []Entry{}
	}
	return s.send(map[string]any{"entries": entries})
}

func hostName(path string) string {
	name := "Host"
	if distro := os.Getenv("WSL_DISTRO_NAME"); distro != "" {
		name = "WSL 2 · " + distro
	} else if version, err := os.ReadFile("/proc/sys/kernel/osrelease"); err == nil &&
		strings.Contains(strings.ToLower(string(version)), "wsl2") {
		name = "WSL 2"
	}
	return name + " · " + filepath.Clean(path)
}
