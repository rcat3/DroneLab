# DroneLab for Windows

Unpack the zip and run `dronelab.exe`. Keep the folder together: the
`.dll` files and `data` folder beside it are part of the app.

It needs 64-bit Windows 10 or 11 with Bluetooth LE (Bluetooth 5 gives much
faster screens and transfers than 4.0). The Visual C++ runtime is in the folder.

The `ffmpeg` folder beside it holds ffmpeg and ffprobe (a GPL build, with its license and
where to get its source), which HiveSight uses to look at, cut and play videos. Keep it too.

It talks to real units over Bluetooth, and to a virtual one on the same computer (tap the status strip, *Find*, then *Start a virtual unit*). A build of your own has the virtual unit only if it's been [built first](../../platforms/host/README.md#building-for-windows).

To pair a unit, open Settings, Paired Phones, Pair a phone on it, then choose
it in the app. Windows shows an "Add a device" notification: click it and type
the code the unit shows.

## Building on Windows

Everything runs on the Windows PC; no Linux machine is needed.

1. Install, with the defaults unless noted:
   - [Git for Windows](https://git-scm.com/download/win)
   - Visual Studio 2022 or the Build Tools, with the *Desktop development with C++* workload
   - Flutter 3.47.9 (the version in `.github/workflows/windows.yml`): unzip it from
     [flutter.dev](https://docs.flutter.dev/install/archive) to a folder such as `C:\flutter`
     and add its `bin` folder to `Path`
2. Turn on Developer Mode (Settings, For developers): Flutter's plugins need symbolic links.
3. In a new terminal:

       git clone https://github.com/rcat3/DroneLab.git
       cd DroneLab
       git submodule update --init third_party/miniaudio
       cd app
       flutter config --enable-windows-desktop
       flutter build windows --release

   The first build takes several minutes.
4. Run `build\windows\x64\runner\Release\dronelab.exe`. Keep that folder together. To
   give the app to someone else, zip the folder and add `msvcp140.dll`, `vcruntime140.dll` and
   `vcruntime140_1.dll` from Visual Studio's `VC\Redist\MSVC\<version>\x64\Microsoft.VC143.CRT`
   (the CI zip does this). The build downloads ffmpeg once (pinned, checked by hash; about 110 MB
   packed) into the build folder and puts it in `ffmpeg\`; without a network the app is built without it,
   and HiveSight's video tools then look for ffmpeg on the `Path`.

Without a build machine, the *Windows app* workflow on GitHub (Actions, Run workflow) builds
the zip and attaches it to the run.

From a Linux computer, `tools/dl build win` can do step 4's build on a Windows PC over ssh:
see [the development notes](../../docs/development/windows-app.md#driving-a-windows-pc-from-linux).
