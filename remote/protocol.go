package main

import (
	"errors"
	"io/fs"
	"strings"
	"unicode/utf8"
)

const (
	protocolVersion = 1
	maxHeader       = 64 << 10
	maxResponse     = 16 << 20
	maxEntries      = 10000
)

var (
	errInvalid     = errors.New("invalid")
	errDenied      = errors.New("denied")
	errTooLarge    = errors.New("tooLarge")
	errUnavailable = errors.New("unavailable")
	errExists      = errors.New("exists")
	errNotFound    = errors.New("notFound")
	errConflict    = errors.New("conflict")
)

type Root struct {
	ID   string `json:"id"`
	Name string `json:"name"`
	Kind string `json:"kind"`
}

type Guest struct {
	ID    string `json:"id"`
	Name  string `json:"name"`
	Kind  string `json:"kind"`
	State string `json:"state"`
}

type Entry struct {
	Name string `json:"name"`
	Kind string `json:"kind"`
	Size *int64 `json:"size,omitempty"`
}

type Request struct {
	Version   int      `json:"version"`
	Op        string   `json:"op"`
	Root      string   `json:"root"`
	Path      []string `json:"path"`
	To        []string `json:"to"`
	Size      int64    `json:"size"`
	Replace   bool     `json:"replace"`
	Recursive bool     `json:"recursive"`
}

func validPart(s string) bool {
	return s != "" && s != "." && s != ".." && len(s) <= 255 && utf8.ValidString(s) && !strings.ContainsAny(s, "/\x00")
}

func validPath(parts []string) bool {
	if len(parts) > 256 {
		return false
	}
	for _, part := range parts {
		if !validPart(part) {
			return false
		}
	}
	return true
}

func (r Request) validate(writable bool) error {
	if r.Version != protocolVersion || !validPath(r.Path) || !validPath(r.To) || r.Size < 0 ||
		(r.Op != "write" && (r.Size != 0 || r.Replace)) ||
		(r.Op != "copy" && r.Op != "delete" && r.Recursive) ||
		((r.Op == "copy" || r.Op == "move") != (len(r.To) > 0)) {
		return errInvalid
	}
	if r.Op == "roots" {
		if len(r.Path) != 0 || r.Root != "" {
			return errInvalid
		}
		return nil
	}
	if r.Root == "" || (r.Op != "list" && len(r.Path) == 0) {
		return errInvalid
	}
	switch r.Op {
	case "read", "list":
	case "copy", "move", "write", "mkdir", "delete":
		if !writable {
			return errDenied
		}
	default:
		return errInvalid
	}
	return nil
}

// Expose stable codes, never system paths, CLI output or internal error text.
func errorCode(err error) string {
	switch {
	case errors.Is(err, fs.ErrPermission):
		return errDenied.Error()
	case errors.Is(err, fs.ErrExist):
		return errExists.Error()
	case errors.Is(err, fs.ErrNotExist):
		return errNotFound.Error()
	}
	for _, code := range []error{errInvalid, errDenied, errTooLarge, errUnavailable, errExists, errNotFound, errConflict} {
		if errors.Is(err, code) {
			return code.Error()
		}
	}
	return errUnavailable.Error()
}
