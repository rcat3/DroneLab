# DroneLab for Windows

Unpack the zip and run `dronelab.exe`. Keep the folder together: the
`.dll` files and `data` folder beside it are part of the app.

It needs 64-bit Windows 10 or 11 with Bluetooth LE (Bluetooth 5 gives much
faster screens and transfers than 4.0). The Visual C++ runtime is in the folder.

It talks to real units over Bluetooth. There's no virtual unit on Windows yet.

To pair a unit, open Settings, Paired Phones, Pair a phone on it, then choose
it in the app. Windows shows an "Add a device" notification: click it and type
the code the unit shows.

## Building

On Windows with Visual Studio 2022 (the *Desktop development with C++*
workload), Flutter and Git, from this folder's parent (`app`), after
`git submodule update --init third_party/miniaudio`:

    flutter build windows --release

The result is in `build\windows\x64\runner\Release`. Turn on Developer Mode
(Settings, For developers) first: Flutter's plugins need symbolic links.
