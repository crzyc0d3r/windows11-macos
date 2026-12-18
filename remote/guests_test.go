package main

import (
	"context"
	"testing"
)

func TestGuestInventory(t *testing.T) {
	if g, w := guestInventory(context.Background(), false, false); len(g)+len(w) != 0 {
		t.Fatal("inventory must be opt-in")
	}
	for kind, sample := range map[string]string{
		"qemu":    "VMID NAME STATUS MEM(MB) BOOTDISK(GB) PID\n  101 Studio running 8192 24.00 932\n102 build stopped 4096 8 0\n102 build stopped 4096 8 0",
		"lxc":     "VMID Status Lock Name\n 101 running  Studio\n 102 stopped backup build",
		"libvirt": " Id   Name        State\n---------\n 3    Studio      running\n -    build       shut off\nerror message",
	} {
		g := parseGuests(kind, sample)
		if len(g) != 2 || g[0].Name != "Studio" || g[1].Name != "build" || g[0].State != "running" || g[0].Kind != kind || g[0].ID == g[1].ID {
			t.Errorf("unexpected inventory %s: %+v", kind, g)
		}
	}
}
