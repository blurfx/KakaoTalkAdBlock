package main

import (
	"context"
	"kakaotalkadblock/internal"

	"github.com/energye/systray"
)

const VERSION = "2.2.8"

const releasesURL = "https://github.com/blurfx/KakaoTalkAdBlock/releases"

func main() {
	ctx, cancel := context.WithCancel(context.Background())
	destroy := func() {
		cancel()
		systray.Quit()
	}
	systray.Run(func() {
		// On macOS, click handlers can only be set once the tray exists.
		setTrayClickHandlers()
		setTrayIcon()
		systray.SetTooltip("KakaoTalkAdBlock")
		systray.AddMenuItem(VERSION, VERSION).Disable()
		checkRelease := systray.AddMenuItem("", "Check latest releases")
		checkRelease.Click(func() {
			openURL(releasesURL)
		})
		checkRelease.Hide()
		systray.AddSeparator()
		go func() {
			tagName, hasNewRelease := internal.CheckLatestVersion(VERSION)
			if hasNewRelease {
				checkRelease.SetTitle("New version available: " + tagName)
				checkRelease.Show()
			}
		}()

		addPlatformMenuItems()

		startupItem := systray.AddMenuItem("Run on startup", "Run on startup")
		if isStartupEnabled() {
			startupItem.Check()
		}
		startupItem.Click(func() {
			if startupItem.Checked() {
				startupItem.Uncheck()
				setStartupEnabled(false)
			} else {
				startupItem.Check()
				setStartupEnabled(true)
			}
		})
		systray.AddMenuItem(exitTitle, "Exit").Click(destroy)

		runAdBlocker(ctx)
	}, func() {
		cancel()
	})
}
