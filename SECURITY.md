# Security

DroneLab is a hobby project, and nobody is paid to run it, so there's no bug bounty and no guaranteed response time.  Despite this, actionable reports are still read and considered.  

## Reporting a problem

**Please don't open a public issue for a security problem.**  Use GitHub's private report instead: on the repository's [Security tab](https://github.com/rcat3/DroneLab/security), choose **Report a vulnerability**.  Only the maintainer sees it.

Say what you found, what it lets someone do, which version (the app's version, or the firmware's, shown in Setup) and the steps to make it happen.  A recording, a log, or a short description is plenty.  You'll get a reply when the maintainer next looks, usually within a week or two.  Once it's fixed, you'll be told, and credited in the release notes if you'd like.

Problems that are not security problems, such as a toy that doesn't connect or a crash, belong in a normal [issue](https://github.com/rcat3/DroneLab/issues/new/choose).

## What counts

The ones that matter most here, because the project controls other people's toys, displays and headsets:

- **Control without consent.**  Anything that lets someone run another person's toys, display, speaker or HiveSight session without that person having allowed them: a bypass of the Permissions rules, a command accepted without a valid signature, a forged sender, or a replayed command.
- **The safety stops not stopping.**  The wearer's STOP, the Guide's BLACKOUT and STOP TOYS, leaving a session, and the lock-out all have to work whatever the other end is doing.  A way to keep a toy running after one of them is a serious bug.
- **Keys and passphrases.**  Your identity key, a direct channel's passphrase or key, or a Guide's token or key being readable, guessable or sent anywhere they shouldn't be.
- **The firmware update path.**  A way to put firmware or a recording on a unit or phone that wasn't made by the project, or the update over Bluetooth accepting a damaged image.
- **Memory-safety bugs** in the firmware's or the app's parsing of what arrives over Bluetooth, ESP-NOW, the network or a file (a text, a picture, a sound, a recording, an invitation).
- **The Guide API and authoring server** accepting someone they shouldn't, or running more than their stated scope.

## What isn't, or isn't fixable

These are known and described in the documentation, so they aren't vulnerabilities, though a suggestion for how to improve them is welcome:

- **Whoever runs a cloud server can hear and read what goes through it.**  Voice and texts over the server are only as private as the server and the people on it.  See [Privacy](docs/privacy.md).
- **Voice in direct mode isn't signed**, so on the open channel someone nearby could talk as another unit.  A channel with a passphrase keeps outsiders off.  This is [described](docs/features/comms.md#direct-mode) as a limit.
- **Anyone holding a direct channel's passphrase is on it**, and someone with physical access to a unit can read its stored channel key out of its settings.
- **Direct mode isn't long range or hardened.**  It's labelled experimental.
- **A person with your unlocked phone, or your unit in their hands, can use them.**  The app and unit don't have a lock of their own.
- **Toys and e-stim hardware are other people's products.**  Their own Bluetooth protocols have no security, and anything near enough can talk to a toy that isn't connected to anyone.  DroneLab can only control who it lets send commands.

## Safety, not only security

DroneLab controls things that touch people: toys, an e-stim box, lights and sound.  If you find a way for it to do something unsafe (a level far above what was set, a stop that doesn't stop, a flashing light that comes on after it was turned off) report it the same way, even if nobody else could trigger it.  The [e-stim safety page](docs/app/e-stim-safety.md) says what the software does and doesn't promise.

## Supported versions

Only the [latest release](https://github.com/rcat3/DroneLab/releases/latest) is supported.  The project is at an early version, and formats and commands still change between releases.  Fixes go into a new release; older ones aren't patched.
