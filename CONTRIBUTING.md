# Contributing

### Requirements

- Go 1.21+
- Windows: [go-winres](https://github.com/tc-hib/go-winres)
- macOS: Xcode Command Line Tools (`xcode-select --install`)

### Development

#### Windows

You have to generate the icon resource file before run for the first time.

```bash
cd winres
go-winres simply --icon icon.ico --arch amd64,386,arm64
```

To build the executable, run batch file.

```bash
./build.bat
```

#### macOS

To build `KakaoTalkAdBlock.app` and `KakaoTalkAdBlock_macOS.zip`, run the shell script.

```bash
./build.sh
```

`go run ./cmd` works as well. The process then uses the Accessibility permission of the terminal it was started from.
