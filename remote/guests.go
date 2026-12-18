package main

import (
	"context"
	"io"
	"os/exec"
	"regexp"
	"strconv"
	"strings"
	"time"
	"unicode"
	"unicode/utf8"
)

// Only inventory is read from the hypervisor. A guest's own SSH account
// authorizes its files. Never use guest names as network addresses or paths.
func guestInventory(ctx context.Context, libvirt, proxmox bool) ([]Guest, []string) {
	var guests []Guest
	var warnings []string
	for _, provider := range []struct {
		enabled   bool
		kind, bin string
		args      []string
	}{
		{libvirt, "libvirt", "/usr/bin/virsh", []string{"--readonly", "--connect", "qemu:///system", "list", "--all"}},
		{proxmox, "qemu", "/usr/sbin/qm", []string{"list"}},
		{proxmox, "lxc", "/usr/sbin/pct", []string{"list"}},
	} {
		if !provider.enabled {
			continue
		}
		rows, err := queryGuests(ctx, provider.bin, provider.args)
		if err != nil {
			warnings = append(warnings, provider.kind+" inventory unavailable. Check the helper account’s permissions and installed tools.")
			continue
		}
		guests = append(guests, parseGuests(provider.kind, rows)...)
	}
	return guests, warnings
}

func queryGuests(parent context.Context, bin string, args []string) (string, error) {
	ctx, cancel := context.WithTimeout(parent, 4*time.Second)
	defer cancel()
	cmd := exec.CommandContext(ctx, bin, args...)
	cmd.Env = []string{"LC_ALL=C", "PATH=/usr/sbin:/usr/bin:/sbin:/bin"}
	out, err := cmd.StdoutPipe()
	if err != nil {
		return "", err
	}
	if err = cmd.Start(); err != nil {
		return "", err
	}
	const limit = 1 << 20
	data, err := io.ReadAll(io.LimitReader(out, limit+1))
	if len(data) > limit || err != nil {
		cancel()
	}
	if cmd.Wait() != nil || len(data) > limit || err != nil {
		return "", errUnavailable
	}
	return string(data), nil
}

var domainLine = regexp.MustCompile(`^([0-9]+|-)\s+(.+?)\s+(running|blocked|paused|in shutdown|shut off|crashed|pmsuspended|no state)$`)

func parseGuests(kind, text string) []Guest {
	var guests []Guest
	seen := map[string]bool{}
	for _, line := range strings.Split(text, "\n") {
		var id, name, state string
		if kind == "libvirt" {
			m := domainLine.FindStringSubmatch(strings.TrimSpace(line))
			if m == nil {
				continue
			}
			name, state = m[2], m[3]
			id = name // numeric IDs disappear on shutdown
		} else {
			f := strings.Fields(line)
			if len(f) < 3 {
				continue
			}
			if _, err := strconv.ParseUint(f[0], 10, 32); err != nil {
				continue
			}
			id, name, state = f[0], f[1], f[2]
			if kind == "lxc" {
				name, state = f[len(f)-1], f[1]
			}
		}
		id = kind + ":" + id
		if seen[id] || len(name) > 255 || len(state) > 48 || !utf8.ValidString(name+state) ||
			strings.IndexFunc(name+state, unicode.IsControl) >= 0 {
			continue
		}
		seen[id] = true
		guests = append(guests, Guest{ID: id, Name: name, Kind: kind, State: state})
		if len(guests) == maxEntries {
			break
		}
	}
	return guests
}
