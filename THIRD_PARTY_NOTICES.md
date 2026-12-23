# Third-party notices

DroneLab's own code is under the [PolyForm Noncommercial License 1.0.0](LICENSE).  It's built on other people's work, which keeps its own license.  This file lists what's included, who made it, and under which license, and where each license's full text is.

The versions are those in use at the time of writing; the exact ones are the submodule commits, `app/pubspec.lock` and `platforms/esp-idf/boards/*/dependencies.lock`.

## Copied or linked into the firmware and the app

Opus and Mbed TLS appear twice.  The computer builds (the virtual unit and the Linux and Windows apps) use the copies in `third_party/`.  The firmware uses the `78/esp-opus` component for Opus and ESP-IDF's own Mbed TLS instead, listed below.  The licenses are the same.

| Component | Used for | License | Full text |
|---|---|---|---|
| [LVGL](https://lvgl.io) 9.6 (`third_party/lvgl`), with the libraries it bundles, such as lodepng, FreeType and the QR code generator | The display's user interface | MIT, © LVGL Kft | `third_party/lvgl/LICENCE.txt`, and the licenses in its `src/libs/` folders |
| [Opus](https://opus-codec.org) 1.6 (`third_party/opus`) and the [`78/esp-opus`](https://components.espressif.com/components/78/esp-opus) component | Voice coding for the hive | BSD 3-clause, © Xiph.Org, Skype, Octasic, Jean-Marc Valin, Timothy B. Terriberry, CSIRO, Gregory Maxwell, Mark Borgerding, Erik de Castro Lopo, Mozilla, Amazon | `third_party/opus/COPYING` |
| [RNNoise](https://gitlab.xiph.org/xiph/rnnoise) 0.2 (`third_party/rnnoise`) | Noise suppression in the voice effects | BSD 3-clause, © Jean-Marc Valin, Amazon, Mozilla and others | `third_party/rnnoise/COPYING`; what was changed is in `DRONELAB.md` there |
| [Mbed TLS](https://github.com/Mbed-TLS/mbedtls) 3.6 (`third_party/mbedtls`) | Hashing and encryption (AES-GCM, PBKDF2) in the firmware | Apache-2.0 or GPL-2.0-or-later, at your choice; DroneLab uses it under Apache-2.0 | `third_party/mbedtls/LICENSE` |
| [Monocypher](https://monocypher.org) (`core/crypto`) | Ed25519 signatures for identities, commands and recordings | BSD 2-clause or CC0, at your choice, © Loup Vaillant, Michael Savage, Fabio Scotoni | `core/crypto/LICENCE.md` |
| [miniaudio](https://miniaud.io) 0.11 (`third_party/miniaudio`) | Sound in and out on the computer builds | Public domain (Unlicense) or MIT-0, at your choice, © David Reid | `third_party/miniaudio/LICENSE` |
| [dr_libs](https://github.com/mackron/dr_libs) (`third_party/dr_libs`) | Reading WAV and MP3 files | Public domain (Unlicense) or MIT-0, at your choice, © David Reid | `third_party/dr_libs/LICENSE` |
| [Unscii](http://viznut.fi/unscii/) 8 (`app/assets/fonts/unscii-8.ttf`) | The app's pixel font | Public domain, by Viznut | Stated on the Unscii page |
| `flutter_pcm_sound` 3.3 (`app/packages/flutter_pcm_sound`), with changes for headset microphones | Sound playback in the app | Public domain (Unlicense) | `app/packages/flutter_pcm_sound/LICENSE`, and `DRONELAB.md` there |

## Firmware components fetched at build time

The ESP-IDF component manager downloads these when the firmware is built, and they're in the firmware you flash from a release (their license files are in the downloaded folders).  They're not stored in this repository.

| Component | Used for | License |
|---|---|---|
| [ESP-IDF](https://github.com/espressif/esp-idf) 5.5, © Espressif Systems, with the open source libraries it carries (FreeRTOS, lwIP, mbedTLS, newlib and others) | The firmware's base: WiFi, Bluetooth, drivers | Apache-2.0, and the licenses of its parts, listed in ESP-IDF's own documentation |
| `espressif/esp_lcd_co5300` | The AMOLED display driver | Apache-2.0 |
| `waveshare/esp_lcd_touch_cst9217` | The touch controller's driver | Apache-2.0 |
| `espressif/esp_lcd_touch`, `esp_io_expander`, `esp_io_expander_tca9554`, `cmake_utilities` | Touch, the board's I/O expander and the build | Apache-2.0 |
| `espressif/esp_codec_dev` | The audio codecs | Apache-2.0 |
| `espressif/libjpeg-turbo` 3.2 | Showing JPEG pictures | BSD-style: IJG and the modified BSD license, and zlib for the SIMD code |

## Built into the Android, Linux and Windows apps

The app is a [Flutter](https://flutter.dev) application, © The Flutter Authors, under the BSD 3-clause license, and uses the packages in `app/pubspec.yaml`, each under its own license (almost all BSD 3-clause, MIT or Apache-2.0): among them `universal_ble`, `opus_codec`, `flutter_secure_storage`, `cryptography`, `pointycastle`, `image`, `share_plus`, `mobile_scanner`, `qr_flutter`, `record`, `fvp`, `video_player`, `shared_preferences`, `flutter_local_notifications`, `flutter_foreground_task`, `bluez` and `dbus`.

The full list, with the versions, is in `app/pubspec.lock`, and each package's license is on its page at [pub.dev](https://pub.dev).

## Shipped alongside the Windows app

- **FFmpeg and ffprobe**, in the `ffmpeg` folder of the Windows zip, are [FFmpeg](https://ffmpeg.org), an unmodified GPL build by BtbN.  DroneLab runs them as separate programs, and isn't part of them, so the GPL applies to them and not to DroneLab.  `ffmpeg-notice.txt` and the build's `LICENSE.txt` come with them, naming the exact build and where its source is, and the source is also offered on request through this repository.  You can replace them with your own builds.

## Protocols and information from other projects

- **Toy protocols.**  The Bluetooth names, services, commands and levels used for Lovense, Magic Motion, We-Vibe and Kiiroo toys come from the device configuration of the [Buttplug project](https://github.com/buttplugio/buttplug) (BSD 3-clause, © Nonpolynomial Labs, LLC).  The drivers in `app/lib/toys/` and `core/app/` are DroneLab's own code written from those descriptions; Buttplug's code isn't included.
- **Mumble.**  The app's Mumble client is its own code, written to the [Mumble protocol](https://www.mumble.info) documentation, and speaks to any Mumble server.  Mumble itself isn't included.
- **Coyote e-stim box.**  DroneLab talks to DG-LAB's Coyote 3.0 over Bluetooth using the protocol DG-LAB has published for it.

## The authoring and Guide tools

The Python tools in `tools/` use packages the user installs themselves (they're named in each tool's requirements, and aren't included here), such as NumPy, Pillow and PyTorch, and optional services and models that run on the user's own computer: [Piper](https://github.com/rhasspy/piper) through the Wyoming protocol for speech, [ComfyUI](https://github.com/comfyanonymous/ComfyUI) for pictures and video, and [Kokoro](https://github.com/hexgrad/kokoro) for speech.  **Models and voices have their own licenses, and some are not for commercial use.**  Check the license of any model before you use its output, particularly for something you share.

## Hardware designs

The housings in `hardware/` are under Creative Commons licenses, and some are based on other people's designs, in particular whyrlpool's [RP2040-LCD-1.28-MSA](https://www.printables.com/model/538771-rp2040-lcd-128-msa).  The licenses and credits, folder by folder, are in [`hardware/README.md`](hardware/README.md#licenses).  The Waveshare board itself is Waveshare's product and design.

## Trademarks

MSA and Millennium are trademarks of MSA Safety Incorporated; Waveshare, Espressif, DG-LAB, Lovense, We-Vibe, Magic Motion, Kiiroo, Mumble and the other names used here belong to their owners and are used only to say what DroneLab works with.  DroneLab is independent of all of them (see the [README](README.md#trademarks)).

## Spotted something missing?

If something here is wrong or left out, or you made something that's in DroneLab and want it credited differently, please [open an issue](https://github.com/rcat3/DroneLab/issues/new/choose) or tell us in [Discussions](https://github.com/rcat3/DroneLab/discussions).
