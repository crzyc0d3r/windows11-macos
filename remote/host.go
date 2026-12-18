package main

import (
	"crypto/rand"
	"errors"
	"io"
	"io/fs"
	"os"
	"path/filepath"
	"strings"
	"syscall"
)

// Request validation rejects traversal and empty mutation paths. Use os.Root
// for every operation (including staging) so a concurrent symlink swap can't
// turn a relative path into one outside the configured directory.
func host(root *os.Root, req Request, body io.Reader, reply *stream) error {
	name, err := hostPath(root, req.Path)
	if err != nil {
		return err
	}
	switch req.Op {
	case "mkdir":
		return root.Mkdir(name, 0755)
	case "write":
		return storeFile(root, name, body, req.Replace)
	}
	info, err := root.Lstat(name)
	if err != nil {
		return err
	}
	if !info.IsDir() && !info.Mode().IsRegular() {
		return errDenied
	}
	switch req.Op {
	case "list":
		if !info.IsDir() {
			return errInvalid
		}
		entries, err := listHost(root, name)
		if err != nil {
			return err
		}
		return reply.entries(entries)
	case "read":
		file, err := openRegular(root, name, info)
		if err != nil {
			return err
		}
		defer file.Close()
		_, err = io.Copy(reply, file)
		return err
	case "delete":
		if req.Recursive && info.IsDir() {
			return root.RemoveAll(name)
		}
		err := root.Remove(name)
		if errors.Is(err, syscall.ENOTEMPTY) {
			return errConflict
		}
		return err
	case "copy", "move":
		dest, err := hostPath(root, req.To)
		if err != nil {
			return err
		}
		if dest == name || strings.HasPrefix(dest, name+"/") {
			return errConflict
		}
		if req.Op == "move" {
			return moveNew(root, name, dest, info)
		}
		if info.IsDir() && !req.Recursive {
			return errInvalid
		}
		return copyNew(root, name, dest, info, len(req.To))
	}
	return errInvalid
}

func virtualTree(name string) bool {
	return name == "proc" || name == "sys" || name == "dev"
}

func allowedRoot(path string) bool {
	first, _, _ := strings.Cut(strings.TrimPrefix(filepath.Clean(path), "/"), "/")
	return filepath.IsAbs(path) && !virtualTree(first)
}

func hostPath(root *os.Root, parts []string) (string, error) {
	if len(parts) == 0 {
		return ".", nil
	}
	if filepath.Clean(root.Name()) == "/" && virtualTree(parts[0]) {
		return "", errDenied
	}
	name := parts[0]
	for _, part := range parts[1:] {
		info, err := root.Lstat(name)
		if err != nil {
			return "", err
		}
		if !info.IsDir() {
			return "", errDenied
		}
		name += "/" + part
	}
	return name, nil
}

func hostChildren(root *os.Root, name string) ([]os.DirEntry, error) {
	dir, err := root.OpenFile(name, os.O_RDONLY|syscall.O_NOFOLLOW|syscall.O_DIRECTORY, 0)
	if err != nil {
		return nil, err
	}
	defer dir.Close()
	files, err := dir.ReadDir(maxEntries + 1)
	if err != nil && err != io.EOF {
		return nil, err
	}
	if len(files) > maxEntries {
		return nil, errTooLarge
	}
	return files, nil
}

func listHost(root *os.Root, name string) ([]Entry, error) {
	files, err := hostChildren(root, name)
	if err != nil {
		return nil, err
	}
	list := make([]Entry, 0, len(files))
	for _, file := range files {
		if !validPart(file.Name()) {
			continue
		}
		entry := Entry{Name: file.Name(), Kind: "other"}
		switch {
		case file.Type()&fs.ModeSymlink != 0:
			entry.Kind = "link"
		case name == "." && filepath.Clean(root.Name()) == "/" && virtualTree(file.Name()):
			// Kernel interfaces may appear to be ordinary files.
		case file.IsDir():
			entry.Kind = "folder"
		case file.Type().IsRegular():
			entry.Kind = "file"
			if info, err := file.Info(); err == nil {
				size := info.Size()
				entry.Size = &size
			}
		}
		list = append(list, entry)
	}
	return list, nil
}

func openRegular(root *os.Root, name string, info fs.FileInfo) (*os.File, error) {
	if !info.Mode().IsRegular() {
		return nil, errDenied
	}
	// Don't block if a regular file is replaced by a FIFO during the open.
	file, err := root.OpenFile(name, os.O_RDONLY|syscall.O_NOFOLLOW|syscall.O_NONBLOCK, 0)
	if err != nil {
		return nil, err
	}
	current, err := file.Stat()
	if err != nil || !os.SameFile(current, info) {
		file.Close()
		return nil, errConflict
	}
	return file, nil
}

func requireAbsent(root *os.Root, dest string) error {
	if _, err := root.Lstat(dest); err == nil {
		return errExists
	} else if !errors.Is(err, fs.ErrNotExist) {
		return err
	}
	return nil
}

func renameDirectory(root *os.Root, name, dest string) error {
	if err := requireAbsent(root, dest); err != nil {
		return err
	}
	return root.Rename(name, dest)
}

func moveNew(root *os.Root, name, dest string, info fs.FileInfo) error {
	if info.IsDir() {
		return renameDirectory(root, name, dest)
	}
	// A hard link publishes a regular file atomically without clobbering an
	// existing name. Undo our link if the source directory is read-only.
	if err := root.Link(name, dest); err != nil {
		return err
	}
	if err := root.Remove(name); err != nil {
		if current, check := root.Lstat(dest); check == nil && os.SameFile(info, current) {
			root.Remove(dest)
		}
		return err
	}
	return nil
}

// Stage in the destination directory so a truncated stream never replaces a
// good file. Creating and replacing are separate operations.
func storeFile(root *os.Root, name string, body io.Reader, replace bool) error {
	existing, err := root.Lstat(name)
	if err != nil && !errors.Is(err, fs.ErrNotExist) {
		return err
	}
	if replace {
		if existing == nil {
			return errNotFound
		}
		if !existing.Mode().IsRegular() {
			return errDenied
		}
		// Directory write access alone must not allow editing a read-only file.
		check, err := root.OpenFile(name, os.O_WRONLY|syscall.O_NONBLOCK|syscall.O_NOFOLLOW, 0)
		if err != nil {
			return err
		}
		check.Close()
	} else if existing != nil {
		return errExists
	}
	tmp := filepath.Join(filepath.Dir(name), ".explorer-"+rand.Text())
	f, err := root.OpenFile(tmp, os.O_WRONLY|os.O_CREATE|os.O_EXCL, 0600)
	if err != nil {
		return err
	}
	defer root.Remove(tmp)
	_, err = io.Copy(f, body)
	if err == nil && replace {
		err = f.Chmod(existing.Mode().Perm())
	}
	if closeErr := f.Close(); err == nil {
		err = closeErr
	}
	if err != nil {
		return err
	}
	if !replace {
		return root.Link(tmp, name)
	}
	current, err := root.Lstat(name)
	if err != nil || !os.SameFile(current, existing) || existing.Size() != current.Size() ||
		!existing.ModTime().Equal(current.ModTime()) {
		return errConflict
	}
	return root.Rename(tmp, name)
}

func copyNew(root *os.Root, src, dest string, info fs.FileInfo, depth int) error {
	if depth > 256 {
		return errTooLarge
	}
	if !info.IsDir() {
		file, err := openRegular(root, src, info)
		if err != nil {
			return err
		}
		defer file.Close()
		return storeFile(root, dest, file, false)
	}
	if err := requireAbsent(root, dest); err != nil {
		return err
	}
	stage := filepath.Join(filepath.Dir(dest), ".explorer-"+rand.Text())
	if err := root.Mkdir(stage, 0700); err != nil {
		return err
	}
	defer root.RemoveAll(stage)
	entries, err := hostChildren(root, src)
	if err != nil {
		return err
	}
	for _, entry := range entries {
		if !validPart(entry.Name()) {
			return errInvalid
		}
		child := filepath.Join(src, entry.Name())
		info, err := root.Lstat(child)
		if err != nil {
			return err
		}
		if err = copyNew(root, child, filepath.Join(stage, entry.Name()), info, depth+1); err != nil {
			return err
		}
	}
	return renameDirectory(root, stage, dest)
}
