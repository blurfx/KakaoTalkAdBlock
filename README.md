# KakaoTalkAdBlock

AdBlocker for KakaoTalk Windows and macOS clients.

## At a glance

![](https://raw.githubusercontent.com/blurfx/KakaoTalkAdBlock/main/kakaotalk.png)

This program runs in the background.

Right-click the tray icon to quit, or to check for new versions.

*Earlier versions of 2.2.0 can be quit by double-clicking the tray icon.*

![](https://raw.githubusercontent.com/blurfx/KakaoTalkAdBlock/main/tray.png)

## macOS

Unzip `KakaoTalkAdBlock_macOS.zip` from the releases and open `KakaoTalkAdBlock.app`. It runs in the menu bar: click its icon to quit, to run it at login, or to check for new versions.

- Allow KakaoTalkAdBlock in **System Settings > Privacy & Security > Accessibility**. It needs the permission to find the ad in KakaoTalk's window. A new version may have to be allowed again.
- The app is not notarized. If macOS refuses to open it, choose **Open Anyway** in **System Settings > Privacy & Security**, or run `xattr -dr com.apple.quarantine KakaoTalkAdBlock.app`.
- macOS does not let an app change another app's window, so the banner is covered with a blank strip rather than cut off.
