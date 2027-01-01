# Text

The Text tab is HiveMind by text, as [Voice](voice.md) is HiveMind by voice.  You text other drones in conversations, as in a chat app: one for everyone who can hear you, one for each channel you're on, and one for each person.  From any conversation you can also put words on their unit's display, or run their [toys](../features/toys.md), with [HiveMind Control](control.md).

<p align="center">
<img src="../images/app/text.png" width="260" alt="The HiveMind Text tab: Broadcast, then the Cloud Server and Direct channels, the one you're on first and the others under it">
&nbsp;
<img src="../images/app/conversation.png" width="260" alt="A conversation with one drone: texts each way, and the commands they sent, one of them not done">
</p>

Back to [the app](README.md).

## Picking a conversation

The tab lists every conversation you can use now, with its last message, and a pink number for any you haven't read.  The number on the tab itself counts them all.  The gear at the top opens *Setup*, as on the Voice tab.

**Hold a message** to react to it, to see its [details](#message-details), to copy its text, or to delete it from this phone (a photo's file with it); others keep theirs.  A **reaction** is one of a row of emoji, or any from the **+** beside them (smiles and laughs, cats, hearts of every color, hands, sad faces, a robot and more): it shows under the message for everyone the conversation reaches who has the app, over the server and directly, with how many gave each.  You have one reaction a message: pick another to change it, or tap yours again, or its chip under the message, to take it back.  Hold a chip to see who gave it.  People on plain Mumble don't see reactions, though you can react to what they send.  As a text or photo comes in you hear two quick high blips in your headphones; *Text tone*, in Setup under *Headphones*, turns them off.

**Photos** go over the server: in your server channel's conversation, in *Broadcast*, and to someone on the server.  The picture button by the text box takes one with the camera or picks one from the phone, and sends it made small enough for the server (most take one of up to about 100 KB, which the app sizes to fit).  Photos show in the conversation, yours and theirs; tap one to see it whole and zoom.  Mumble's own apps see them too, and send them that the app shows.  Over direct mode a message is far too small for a photo, so the button isn't there in a direct channel's conversation.  Deleting a conversation deletes its photos from the phone.
  In a channel's conversation, the pink count by its name says how many are in it, you included; tap it, or *Details* in the ⋮ menu, for the channel's details: its name and type, for the server its address, path and how the voice goes, for direct its frequency, Long Range, whether it takes a passphrase and its id, how many messages there are, and everyone in it, each to tap for their card, with icons for what they let others control.  See [Channel details](#channel-details) for who can command a server channel.  For a direct channel with a passphrase, *Invite someone* is there too.  *Channels* lists the server's and Direct's channels as the Voice tab does (see [Channels](voice.md#channels)): the one you're on first, which opens its conversation, and the rest under it: tap one to move there, and its conversation opens once you're on it.

- **Channels**:
  - **Broadcast**: everyone who can hear you, by any link: your server channel and your direct channel together.
  - **Your server channel**, with a cloud: everyone in it, on the server.
  - **Your direct channel**, with an antenna: every unit on it nearby.
- **People**: everyone about, on the server or heard nearby over direct mode, each once even if they're on both.  Tap someone's avatar for their details, as on the [Voice](voice.md#whos-there) tab: how they're linked, their unit, and muting them.  The *Message* button there opens their conversation.
- **Offline**: conversations with people who aren't about, and channels you're not on, to read back.  They're back under *Channels* or *People* once they can be reached.

Conversations are kept on the phone, the last 300 messages of each, so they're still there when the app starts again.  **Hold** one to delete it, or use the menu (⋮) inside it.  It starts afresh the next time someone texts it.  In a conversation with one person, the menu's **Details** shows who they are, as their avatar does.

## Notifications

A text that comes in while you're not looking at its conversation shows as a notification, with the conversation's latest texts and the sender's avatar.  Tap it to open the conversation.  Reading the conversation clears it.  Commands for your display or toys don't notify you: they're only noted in the conversation.  A [permission request](permissions.md#requests) does, with its own notification, and shows as a card in the conversation it came by.

In *Setup*, under *Notifications*:

- **Text messages** turns them on or off, for every conversation.
- **Calls** rings the phone too for a [call](voice.md#calls), with its ringtone (off at first: calls ring in the headphones), and **Missed calls** tells you of one you didn't answer.
- **Unit battery low** tells you when your unit's battery is down to 15%, unless it's charging.

The button by each (sliders) opens Android's own settings for it: its sound, whether it pops up on screen, shows on the lock screen and in the status bar, and so on.

## Texting

Type in the box at the foot of a conversation and tap send.  Anyone can text you, and you anyone: texts don't need anyone's permission, as they only go to the app, never to the display.

- **Over the server**, texts are Mumble's own text messages: those in a channel's conversation go to the channel, and those to one person go to them alone.  So people in Mumble's own apps, on a computer, see them too, and can text you back.
- **Over direct mode**, your unit carries them to the others nearby: a long one goes in up to six parts, 654 bytes in all. That's 654 plain letters, fewer with accented letters (2 bytes each) or emoji (4). The box stops there, and counts down the last 100.
- **To one person**, a text goes both ways they can be reached, over the server and directly, and they see it once.  The app knows the two copies by the message's id, so the same words sent twice on purpose show twice.  Words for their display and commands for their toys go both ways too: their unit does each once, by whichever way it allows, so allowing them for either is enough.
- **Broadcast** goes both ways at once.  Someone who hears you both ways sees it once, under their Broadcast.  (One from a Mumble app to the channel shows in the channel's conversation.)

You need a link to send: someone who can't be reached just now says so in place of the box.

## Inviting someone to your server

To bring someone onto the server you use, open a conversation with them (one person, a direct channel or Broadcast), tap **⋮** and pick **Invite to your server**.  It goes as a text, over direct mode or the server, the same way any text there does.  It carries the server's address, port and password from your *Setup → Server*.

The text shows as an invitation with a **Join server** button.  One tap sets up their app for that server in *Setup → Server*, keeping their own name, and connects.  If they were on a different server, the app checks with them first, since it leaves that one for the new one.  The old one stays in their saved servers, to switch back to.  Once they're on it, the button shows *Joined*.  An app too old to know invitations shows the text as it is, with everything needed to join by hand.  The list of conversations and notifications show *Invitation to the server …* and never the password.

To share one of your [Vibe patterns](patterns.md#sharing-one), tap **⋮** and pick **Share a pattern**.  It shows as the pattern's shape with a **Save** button.

Anyone the text reaches can read the password.  On a direct channel with a passphrase, that's only its members.  On the open direct channel, it's anyone nearby, and the app warns you before you send.

## Message details

**Hold a message** and pick **Details** to see how it came, or went: for testing how far direct mode reaches, and whether relaying helps.

- **The message**: who sent it, who it was for (you alone, everyone in a channel, or everyone who can hear them), when it came or went to the millisecond, and its size in bytes and characters.
- **Each way it came**, the first first: one to one person usually comes both ways, so the second says how much later it came.
  - **Server**: the server, the channel (or private), and its size as sent.
  - **Direct**: the channel, with an (i) for its frequency, Long Range, access and id as they were then; how many packets went on the air, their size, and that each is sent three times.  Then how many of those sends your unit heard (green all, amber half or more, red fewer), how many copies were relayed by another unit, the signal's range in dBm, and how long the copies were spread over.
- **Each packet**: every copy heard, with its signal, whether it came directly or relayed, and how long after the first.  A part that never came is marked *Never came*.

For your own messages it shows how they went: other units don't say which copies they heard.  Copies that come while Details is open are added as they come.  Messages from before the app kept details say so, as do commands, which keep none.  Signal strength on a relayed copy is from the unit that relayed it.  When a long text comes with a crowd of copies, the unit passes the text itself to the phone first, so Details may count fewer copies than really came.

## Their display

**Display**, under *Display unit* in the **HiveMind Control button**'s menu (a remote) at the top of a conversation, puts words or a picture on their unit's display.  To a channel, it goes to everyone in it.  Their display switches to it, and goes back to what it was showing after the time you pick (5 s to 5 min), or keeps it until they swipe away (*Until they move on*, the slider's far right).  They can swipe away at any time.

<img src="../images/app/text_terminal.png" width="300" alt="Their display: the words, the letter size, Add a line or Replace, Clear their display, and Switch to it">

**TEXT** goes on their [Terminal](../features/terminal.md), in blocky green letters, just as you type it, with no name added, and the same choices as typing on your own Terminal:

- **Letter size** (the `T` icon): *AUTO*, the biggest letters the whole message fits in, or 8 to 48 px.
- **ADD A LINE** puts it under what's already there; **REPLACE** puts it in its place.

**PICTURE** shows a picture: one of yours (the first circle: take a photo or choose one), or one of the pictures built into every unit.  Yours go over the server only, made the size of their screen (a GIF goes as it is, up to 640 px across, and plays).  When you pick a still one, you crop it: what's in the circle, the shape of their round screen, fills their display; make the circle smaller to zoom in.  **Fit whole** (or the fit button by the crop button, later) sends the whole picture fitted to their screen instead, and the crop button takes you back to change it.  The built-in ones are on every unit already, so they work in [direct mode](../features/comms.md#direct-mode) too.  A picture of yours is kept on their unit after it shows, at the end of its [Images](../features/images.md#pictures-from-others), until they delete it or it restarts.

**Clear their display** empties their Terminal, and takes their display back to what it was showing before you put something on it.

It only shows if they [allow you](#who-can-put-words-on-your-display).  The Terminal has plain capital letters, numbers and punctuation: anything else, like emoji, shows as `?`.

No name is shown, but it isn't anonymous: their unit knows who sent it, as it has to in order to check they allow you, and shows the last sender on its *Hive Display* page.  Their app notes it in your conversation, and in their [command log](permissions.md#command-log).

## Channel details

For a server channel, the details also say **who can command it**, which means sending it toy, display or sound commands, or a STOP (see [Commands to a channel](control.md#commands-to-a-channel)), and **Offering control**: a count of the people in the channel, you included, who let others control each of Vibe, E-stim, Display and Sounds.  Everyone sees who can command the channel.  Those the server lets manage the channel, its admins, also get:

- **Block commands to this channel**: nobody can send to the whole channel, commanders included.
- **Add a commander**: pick someone in the channel, yourself included, who has an identity key.  Once there's a commander, only the commanders can command the channel.  The ✕ by a commander takes them off, and with none left the channel is open again.

Only those the server lets manage the channel can name commanders: being one gives no say in the list.  The app keeps the list as lines in the channel's description, which the server sends to everyone and tells of every change, so a change shows on every phone within a moment.  Editing the description by hand in another Mumble app works too, but leave the lines starting `DroneLab:` alone.  A channel with no such lines is open.  To make someone an admin of a channel on your own server, see [Setting up a Mumble server](../features/comms.md#setting-up-a-mumble-server).

## Their toys

**Vibe**, under *Toys* in the **HiveMind Control button**'s menu at the top of a conversation, opens [Toys](control.md#toys), for the toys of the person, or of everyone in the channel, by channel.

## What a conversation shows

Texts, yours on the right in pink and theirs on the left in green, with who sent each in a channel.

Between them, in gray, are the commands for the display and the toys, sent each way: *You put "WE ARE THE HIVE" on their display*, or *RubberCat2 set your toys on V1 to 8*.  One your unit didn't do is in red, *not done*, so you can see who's trying.  It may not be allowed, or your unit may be set to ignore ones sent to everyone or to the whole channel.  Tap *change them* under it to go to [Permissions](permissions.md), whose [log](permissions.md#command-log) says why.  Dragging a slider makes one line, not one for every step.

Someone you've muted (*Mute for me*, in their details) is muted here too: their texts and commands are ignored, and your unit doesn't do their commands, whoever they're for.

## Who can put words on your display

You choose who can put words or pictures on your display (*Display*, one permission for both) in [Permissions](permissions.md), as for your [toys](control.md#who-can-control-your-toys), with a list of its own.  It's **Allowed** to start with: the first time someone sends you words, nothing shows, and it comes in as a [request](permissions.md#requests) for you to accept or decline.

Someone's known by their identity, not their name: their app signs each command with a key only it has.  So it's one entry whether they reach you over the server or direct, and someone else can't pass as them by using their name.  Someone new who uses a name already on the list is marked ⚠: it's someone else.
