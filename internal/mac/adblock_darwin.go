//go:build darwin

// Package mac hides the banner ad of KakaoTalk for Mac.
package mac

/*
#cgo CFLAGS: -x objective-c -fobjc-arc
#cgo LDFLAGS: -framework Cocoa -framework ApplicationServices -framework QuartzCore

#include <stdbool.h>

void ktabStart(void);
void ktabStop(void);
bool ktabIsAccessibilityTrusted(void);
void ktabOpenAccessibilitySettings(void);
*/
import "C"

import "context"

// Run starts hiding ads until ctx is cancelled. It must be called after the
// Cocoa application has been set up, e.g. from the systray ready callback.
func Run(ctx context.Context) {
	C.ktabStart()
	go func() {
		<-ctx.Done()
		C.ktabStop()
	}()
}

// IsAccessibilityTrusted reports whether the process may inspect other apps'
// windows, which is required to find the ad.
func IsAccessibilityTrusted() bool {
	return bool(C.ktabIsAccessibilityTrusted())
}

// OpenAccessibilitySettings opens the Accessibility pane of System Settings.
func OpenAccessibilitySettings() {
	C.ktabOpenAccessibilitySettings()
}
