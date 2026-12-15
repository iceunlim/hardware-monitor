**English** | [简体中文](README.zh-CN.md)

# GlassMonitor

A macOS 26 menu bar hardware monitor with a Liquid Glass popover panel. Built for Hackintosh and Apple Silicon Macs — all sensor data is read without root privileges.

![GlassMonitor panel (discrete GPU)](docs/panel.png)

On machines with a discrete GPU, the GPU card displays temperature, power, fan speed, VRAM, and clock frequencies. On integrated-GPU-only machines, unavailable metrics are automatically collapsed and replaced with Shared Memory and the peak/average usage within the chart window:

![GlassMonitor panel (integrated GPU)](docs/panel-igpu.png)

Menu bar readouts are grouped by hardware domain, with temperature and usage sharing a single icon:

![Menu bar readouts](docs/menubar.png)

## Features

- **Grouped Menu Bar Readouts**: Each hardware domain uses one icon (CPU / GPU / Memory / Network), with temperature and usage distinguished by unit (`°C` / `%`) and freely multi-selectable. Values use monospaced digits and fixed widths so the menu bar never jitters as readings change. Network rates share the same bit/s scale as the panel, using compact `K` / `M` / `G` suffixes in the menu bar; all readouts sit on a single horizontal row. The network group uses up/down arrows without repeating an icon, and every column reserves a fixed width so changing numbers never shift adjacent items.
- **Arrowless Glass Panel**: Clicking the menu bar icon opens the panel directly beneath it without a popover arrow. The panel appears as a non-activating window so it never steals keyboard focus from the active app, and automatically dismisses when clicking outside, pressing Esc, switching Spaces, or changing display parameters.
- **Bilingual (English & Simplified Chinese)**: Automatically follows the system language, or can be switched in Settings under **Language** (`Follow System`, `简体中文`, or `English`) with an automatic relaunch to take effect.
- **Dedicated Settings Window**: Clicking the gear button opens a standalone Settings window with dedicated tabs (**General**, **Fans**, **Menu Bar**, **Updates**) instead of crowding preferences into a long menu.
- **Four Fixed-Size Glass Cards**: CPU, GPU, Memory, and Network are arranged in a 2×2 grid with fixed 226×192 pt frames, preventing card height changes or grid jitter when values update.
- **Top Info Header**: Shows peripheral battery & charging chips (Apple / Bluetooth via IORegistry, Logitech HID++ 2.0, Compx 2.4G keyboards & mice, Razer, and SteelSeries; polled on demand only while the panel is open, with custom aliases in Settings), user-selected live fan speeds (wrapping cleanly across rows), and uptime.
- **CPU**: Total usage, per-core load, temperature, busiest core, CPU fan speed, and base ~ max turbo frequency. The fan row is labeled `Fan` and auto-detected from SMCSuperIO (`CPUFAN` first, then `Pump`, then the fastest running channel); if `CPUFAN` reads 0 or your cooler is connected to another header, you can manually assign the CPU fan channel in Settings → Fans. On Apple Silicon, temperature comes from SMC `TCMb` (overall CPU average); fanless models (such as MacBook Air) hide the fan row and leave the frequency range blank.
- **GPU**: Usage, temperature, power, fan speed, VRAM, core/memory clocks, and real-time chart. Fans display RPM when reported by the driver or percentage when only duty cycle is available (e.g., Polaris/Baffin), without misreporting an unreported `0 RPM` as stopped. Each card displays real data from a single GPU at a time; multi-GPU machines (e.g., UHD 630 + RX 6900 XT) can switch GPUs via the dropdown in the card header (defaulting to the discrete GPU), with independent chart histories and synchronized menu bar readouts. Integrated GPUs lack dedicated fans, power, or clock channels, so their card displays Shared Memory and peak/average usage over the current chart window. Apple Silicon AGX accelerators similarly expose usage and Shared Memory, with GPU temperature provided by SMC `Tg0*` channels.
- **Memory**: Memory pressure, Used / Total, and App / Wired / Compressed / Cached breakdown.
- **Network**: Upload/download throughput, session cumulative traffic, interface switcher, and throughput chart. The card header dropdown lets you switch between **Auto** (following macOS's primary route, the default), **All Physical** (aggregated across physical NICs without double-counting `bond` link aggregation or tunnels), or any individual physical, `bond`, or active VPN (`utun`) interface with per-interface chart histories and synchronized menu bar readouts. Rates are displayed in bytes per second (B/s): the card keeps two decimals with a rollover at 1000 (e.g. `100.00 MB/s`), while the menu bar uses a compact fixed-width readout that rolls over at 100 (e.g. `0.1G`).
- **Preferences**: Four tabs in Settings (**General**, **Fans**, **Menu Bar**, **Updates**) — UI language, peripheral battery toggle & custom aliases, header fan visibility, CPU card fan channel, chart window (1 / 3 / 5 min), refresh interval (1–5s), per-core load toggle, menu bar readouts, and Launch at Login (`SMAppService`, no helper app or root required).
- **Auto Updates**: The **Updates** tab checks GitHub Releases daily, downloads the architecture-matching zip, verifies it against the GitHub-provided SHA256 digest, and uses a standalone script to back up, replace, and relaunch the app after exit (with automatic rollback on failure). Auto-install can also be disabled to download manually when a new version is available.

## Localization

UI strings use Apple's standard `.lproj` + `String(localized:)` mechanism in:

- `Resources/en.lproj/Localizable.strings`
- `Resources/zh-Hans.lproj/Localizable.strings`
- `InfoPlist.strings` in the same directories for localizing the app name

`Scripts/build.sh` copies these into `Contents/Resources`. The app follows the system language by default, or can be overridden in Settings; an explicit choice writes to the app's own `AppleLanguages` (the same mechanism as macOS per-app language settings) and relaunches (`Bundle.main` resolves language only at process launch). To add a new language, duplicate an `.lproj` folder and register it in `CFBundleLocalizations` inside `Scripts/build.sh`.

## Data Sources

| Metric | Source |
| --- | --- |
| GPU Usage / VRAM or Shared Memory | `IOAccelerator` → `PerformanceStatistics` (sampled per device, never merged) |
| GPU Fan | `PerformanceStatistics` `Fan Speed(%)` duty cycle and `Fan Speed(RPM)` (some ASICs do not publish RPM) |
| GPU Temperature (Apple Silicon) | AppleSMC `Tg0*` channels |
| CPU Temperature / Fans | AppleSMC, SMCSuperIO `Sensors` channels (`CPUFAN` / `SYSFAN` / `AUXFAN`…) |
| Memory & Swap | Mach `host_statistics64`, `sysctl vm.swapusage` |
| Network | `sysctl` (`NET_RT_IFLIST2`) 64-bit link counters (`getifaddrs` fallback) |
| Peripheral Batteries | IORegistry `BatteryPercent` (Apple / Bluetooth) & `IOKit.hid` (Logitech HID++ 2.0, Compx 2.4G, Razer, SteelSeries) |
| CPU Base / Max Turbo Clock | `sysctl hw.cpufrequency` and firmware P-State table (Intel only) |

### Honest Limitations

- Because the app does not run as root or install a privileged kernel driver, it **cannot read real-time per-core/all-core Intel CPU frequencies** (which requires reading MSRs in kernel space). On Intel Macs/Hackintoshes, the CPU card shows the firmware-declared base-to-max-turbo range rather than a live clock.
- **Apple Silicon has neither `hw.cpufrequency` nor a firmware P-State table**: live or nominal core clocks cannot be read without calling IOReport or `powermetrics`, so the CPU card omits frequency on Apple Silicon instead of fabricating a number.
- **AGX `PerformanceStatistics` only exposes usage and system memory allocation counts**: temperature, power, core clocks, and fans have no channels there. GPU temperature is read from SMC `Tg0*`, while unavailable metrics show `—` or are collapsed. `In use system memory` reflects driver-mapped system memory, not dedicated VRAM.
- **Intel iGPUs (e.g., UHD 630) on macOS only publish usage and shared memory counts**: there are no `PerformanceStatistics` channels for temperature, power, core clock, or fan, and SMC usually lacks a `TG0*` temperature key. Power/fan rows are hidden for iGPUs (which have no dedicated fan), GPU temperature is only shown if SMC actually provides a GT reading, and `gart*` counters (GART mapping window) are not displayed as VRAM usage.
- **AMD `Fan Speed(RPM)` depends on the ASIC**: Navi (`AMDRadeonX6000`, e.g., RX 6900 XT) reports non-zero RPM (838 RPM in the sample screenshot), whereas Polaris/Baffin (`AMDRadeonX4000`, e.g., Radeon Pro WX 4100, RX 560) on macOS typically only publish `Fan Speed(%)` duty cycle with RPM reported as 0 (verified on a real WX 4100). A `0` means "no tachometer reading from the driver", not a stopped fan — when duty cycle is available, the panel displays the percentage instead of reporting stopped. To verify whether the fan is physically spinning, check thermal equilibrium under load, rapid cooldown after unloading, or inspect physically.
- `TCHP` is the charger/chassis proximity temperature and is never used as CPU temperature; Apple Silicon CPU temperature uses `TCMb` / `TCMz`.
- Availability of real-time clocks, specific SMC keys, and motherboard fan channels depends on the machine model, EFI, and installed kexts; missing sensors display `—` rather than fabricated values.
- No mock or placeholder data is ever used, and metrics from multiple GPUs are never mixed into a single card.

## Tested Environments

The screenshots above are from two Hackintosh machines; Apple Silicon support was verified on a MacBook Air via `sysdump`:

| Item | Discrete GPU | Integrated GPU | Apple Silicon |
| --- | --- | --- | --- |
| Model | MacPro7,1 (Hackintosh) | iMac20,1 (Hackintosh) | MacBook Air (Mac16,12) |
| CPU | Intel Core i5-14490F (6P / 16T) | Intel Core i5-8500 (6C / 6T) | Apple M4 (4P + 6E) |
| GPU | AMD Radeon RX 6900 XT 16 GB | Intel UHD Graphics 630 | Apple M4 (10-core GPU) |
| Memory | 32 GB | 16 GB | 16 GB |
| OS | macOS 26.7.3 (25G342) | macOS 26.7.3 (25G342) | macOS 27.2.1 (26B131) |

Multi-GPU dropdown switching was verified for interaction and data isolation on a single-GPU machine by injecting a second virtual GPU; discrete and integrated GPU card layouts were confirmed on the two Hackintosh machines above. On Apple Silicon, CPU/GPU/memory/battery temperatures, GPU usage and shared memory, and CPU/memory/network readouts were verified; the fanless MacBook Air reports an empty fan list.

## Build

Requires macOS 26 and full Xcode 26+ (Swift 6.2+ toolchain). No `.xcodeproj` is needed.

The app target uses SwiftUI macros, and the `SwiftUIMacros` plugin only ships with full Xcode — running `Scripts/build.sh` with only Command Line Tools installed will fail. You can still build the sensor diagnostic tool standalone:

```bash
swift build -c release --product sysdump
```

Full app build:

```bash
bash Scripts/build.sh release
open build/GlassMonitor.app
```

The script builds in release mode, assembles `build/GlassMonitor.app`, copies `Resources/*.lproj` localizations, generates `AppIcon.icns` from `Resources/AppIcon.png`, and applies ad-hoc code signing. Binary paths are resolved via `swift build --show-bin-path` for both `arm64` and `x86_64`.

The version number is sourced solely from `VERSION` (`x.y.z`) at the repo root, and `CFBundleVersion` defaults to the git commit count (override with `BUILD_NUMBER=123 bash Scripts/build.sh release`). Pushing to `main` triggers `.github/workflows/build.yml` to build both `arm64` and `x86_64` artifacts with versioned zip and artifact names. If the `v<version>` tag does not exist yet, the workflow tags the commit and publishes a GitHub Release; if the tag already exists, it builds without re-releasing.

To run sensor diagnostics:

```bash
swift run -c release sysdump
```

## License

[MIT](LICENSE)
