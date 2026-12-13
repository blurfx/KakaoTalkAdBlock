//go:build darwin

package mac

import (
	"os"
	"os/exec"
	"path/filepath"
	"strings"
	"testing"
)

func TestLaunchAgentIsValidPlist(t *testing.T) {
	executable := "/Applications/Kakao & <Friends>/KakaoTalkAdBlock.app/Contents/MacOS/KakaoTalkAdBlock"
	path := filepath.Join(t.TempDir(), "agent.plist")
	if err := os.WriteFile(path, launchAgent(executable), 0o644); err != nil {
		t.Fatal(err)
	}
	if output, err := exec.Command("plutil", "-lint", path).CombinedOutput(); err != nil {
		t.Fatalf("plutil -lint: %v: %s", err, output)
	}
	for key, want := range map[string]string{
		"Label":              launchAgentLabel,
		"ProgramArguments.0": executable,
		"RunAtLoad":          "true",
	} {
		output, err := exec.Command("plutil", "-extract", key, "raw", "-o", "-", path).Output()
		if err != nil {
			t.Fatalf("plutil -extract %s: %v", key, err)
		}
		if got := strings.TrimSpace(string(output)); got != want {
			t.Errorf("%s = %q, want %q", key, got, want)
		}
	}
}

func TestSetStartupEnabled(t *testing.T) {
	t.Setenv("HOME", t.TempDir())
	if IsStartupEnabled() {
		t.Fatal("startup enabled before it was set")
	}
	if err := SetStartupEnabled(true); err != nil {
		t.Fatal(err)
	}
	if !IsStartupEnabled() {
		t.Fatal("startup not enabled after enabling it")
	}
	if err := SetStartupEnabled(false); err != nil {
		t.Fatal(err)
	}
	if IsStartupEnabled() {
		t.Fatal("startup still enabled after disabling it")
	}
	if err := SetStartupEnabled(false); err != nil {
		t.Fatalf("disabling twice: %v", err)
	}
}
