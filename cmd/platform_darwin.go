//go:build darwin

package main

import (
	"context"
	"kakaotalkadblock/internal/mac"
	"kakaotalkadblock/winres"
	"os/exec"
	"time"

	"github.com/energye/systray"
)

const exitTitle = "Quit"

func setTrayClickHandlers() {
	showMenu := func(menu systray.IMenu) {
		menu.ShowMenu()
	}
	// Menu bar items open their menu on a primary click on macOS.
	systray.SetOnClick(showMenu)
	systray.SetOnRClick(showMenu)
}

func setTrayIcon() {
	systray.SetIcon(winres.IconData)
}

func openURL(url string) {
	exec.Command("open", url).Start()
}

func addPlatformMenuItems() {
	if mac.IsAccessibilityTrusted() {
		return
	}
	item := systray.AddMenuItem("Allow Accessibility Access…", "Required to find KakaoTalk ads")
	item.Click(mac.OpenAccessibilitySettings)
	go func() {
		for !mac.IsAccessibilityTrusted() {
			time.Sleep(2 * time.Second)
		}
		item.Hide()
	}()
}

func isStartupEnabled() bool {
	return mac.IsStartupEnabled()
}

func setStartupEnabled(enable bool) {
	mac.SetStartupEnabled(enable)
}

func runAdBlocker(ctx context.Context) {
	mac.Run(ctx)
}
