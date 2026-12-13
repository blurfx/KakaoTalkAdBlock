//go:build windows

package main

import (
	"context"
	"kakaotalkadblock/internal"
	"kakaotalkadblock/internal/win"
	"kakaotalkadblock/winres"
	"os/exec"

	"github.com/energye/systray"
)

const exitTitle = "E&xit"

func setTrayClickHandlers() {
	systray.SetOnRClick(func(menu systray.IMenu) {
		menu.ShowMenu()
	})
}

func setTrayIcon() {
	systray.SetIcon(winres.IconData)
}

func openURL(url string) {
	exec.Command("rundll32", "url.dll,FileProtocolHandler", url).Start()
}

func addPlatformMenuItems() {}

func isStartupEnabled() bool {
	return win.IsStartupEnabled()
}

func setStartupEnabled(enable bool) {
	win.SetStartupEnabled(enable)
}

func runAdBlocker(ctx context.Context) {
	internal.Run(ctx)
}
