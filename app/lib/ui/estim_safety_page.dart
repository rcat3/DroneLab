import 'package:flutter/material.dart';

import '../toys/phone_estim.dart';
import 'theme.dart';
import 'widgets.dart';

/// The E-stim safety notes: who shouldn't use it, where the pads never go, how to place them, how to use it, what
/// to do when something is wrong, and what it means to let others play it. Agreed to once (and again when
/// [estimSafetyVersion] goes up) before E-stim can be set up, and always readable from Setup → E-stim.
/// docs/app/e-stim-safety.md has the same, for reading outside the app: change them together.
class EstimSafetyNotes {
  final String title;
  final List<String> points;
  final String? lead;
  const EstimSafetyNotes(this.title, this.points, {this.lead});
}

const estimSafetyNotes = [
  EstimSafetyNotes(
    'Your responsibility',
    lead: 'Please read this part carefully.',
    [
      'You use E-stim, and let anyone else use it on you, entirely at your own risk. You alone are responsible for what happens, to you and to anyone else, from using it or from letting it be used.',
      'DroneLab and its authors and contributors give no warranty of any kind, and accept no liability for any injury, harm, loss or damage that comes from E-stim, from these notes being wrong or incomplete, or from the app or a box not behaving as expected.',
      'The app tries to keep strength within the limits you set, but software and radio links can fail. Never rely on the app alone to keep you safe.',
    ],
  ),
  EstimSafetyNotes(
    'Before anything else',
    [
      'E-stim is for adults who want it, sober and in their right mind. Keep it away from children.',
      'You are responsible for what you do with it, and for who you let play it.',
      'These notes are general. They are not medical advice, and they cannot cover everyone.',
    ],
  ),
  EstimSafetyNotes(
    'Do not use it at all if you',
    lead: 'Electrical stimulation can make these worse, or be dangerous in them.',
    [
      'have a pacemaker, or any electronic or metal implant',
      'have a heart condition, epilepsy, asthma, a clotting or bleeding disorder, thrombosis, or a blood vessel or brain circulation problem',
      'are pregnant or breastfeeding',
      'have or have had cancer or a tumour',
      'are allergic to the electrode materials or gel',
      'have broken skin, dermatitis or eczema where the pads go, or little feeling there',
      'are unwell or in treatment for something',
      'are under 18, or cannot judge for yourself and say clearly how it feels',
    ],
  ),
  EstimSafetyNotes(
    'Ask a doctor first if you',
    [
      'have diabetes or high blood pressure',
      'have had surgery, or are recovering from it',
      'have a long-term illness, or a condition these notes do not mention',
      'are elderly or frail',
    ],
  ),
  EstimSafetyNotes(
    'Pads never go',
    lead: 'Current that crosses the heart can stop it.',
    [
      'on the head, the face or in the mouth',
      'on the neck or throat',
      'on the chest, or anywhere the current could run through the heart: chest to back, left to right across the chest, or from one arm to the other',
      'on the nipples or near them',
      'on open wounds, sprains, bruised or bleeding skin, or over an injury',
    ],
  ),
  EstimSafetyNotes(
    'Placing the pads',
    [
      'Start on the inner thighs or the lower abdomen below the navel. Move to more sensitive places only once you know how it feels.',
      'Take care behind the knees, and on the ankles, soles, toes and tops of the feet: they cramp easily.',
      'Keep each pad flat against clean skin, with the whole pad touching. A pad that only half touches can sting or burn; one that is too big feels weak.',
      'Use the right pads for the box, and do not cut them down: a smaller pad concentrates the current.',
      'Never let the two pads of a channel touch each other.',
      'Plug the leads only into the box. Nothing else, and never a wall socket.',
      'Turn the strength to 0 (STOP) before you move or change a pad, never while it is on.',
      'Do not use two devices on the same place at once.',
    ],
  ),
  EstimSafetyNotes(
    'Using it',
    [
      'Always start from 0 and go up slowly. Never start suddenly at a high level.',
      'You feel it less the longer you use it, so you turn it up without noticing, and can end up well past what the skin can take. Your limits are there for this: set them low, and set them again every time you turn E-stim on.',
      'Different pads, materials and places feel different at the same number, so set your limits again when any of them change.',
      'Do not keep it on the same place for 30 minutes or more. Stop and rest until the feeling is back to normal.',
      'A steady fast stimulation wears off in feeling quickly. Presets that change and rest are kinder: pulses of 1 to 10 seconds with rests of the same.',
      'Not while driving, working with machinery, asleep, in a bath or shower or any damp place, or near anything flammable.',
      'Do not open, drop or crush the box. If it swells, smells or gets hot, stop using it and take the pads off.',
    ],
  ),
  EstimSafetyNotes(
    'If something is wrong',
    lead: 'Redness, burning, stinging, dizziness, a racing or uneven heart, or cramps.',
    [
      'Press STOP, take the pads off, and rest.',
      'If it is severe, or does not settle after resting, get medical help at once.',
    ],
  ),
  EstimSafetyNotes(
    'When others can play your box',
    lead: 'In DroneLab, other people can send your box levels, only if you allow them.',
    [
      'Nobody can play your box until you set your limits and allow them in Permissions, and it is never open to everyone. Allow only people you trust with your body.',
      'What they send is a share of your own limits. It never goes above what you set here, and it climbs only as fast as your rise setting lets it.',
      'Keep a way to stop that you can reach and use, whatever else is going on: STOP in the app, turning E-stim off in Setup, switching the box off, or taking the leads out. If you are tied, gagged or otherwise unable to reach one, someone you trust must be there and able to.',
      'If the box and phone lose touch, the box drops to 0 and starts again from 0 when it is back, with your limits kept. Do not rely on that to protect you: stay within reach.',
      'Never leave it connected and playing with nobody watching.',
    ],
  ),
];

/// The notes, with the button that agrees to them (if [estim] hasn't yet).
class EstimSafetyPage extends StatelessWidget {
  final PhoneEstim? estim;
  const EstimSafetyPage({super.key, this.estim});

  @override
  Widget build(BuildContext context) {
    final agreed = estim?.safetyAgreed ?? true;
    const small = TextStyle(color: Kc.muted, fontSize: 13);
    return Scaffold(
      appBar: AppBar(title: const Text('E-stim safety')),
      body: Column(children: [
        Expanded(
          child: ListView(padding: const EdgeInsets.all(16), children: [
            for (final s in estimSafetyNotes) ...[
              SectionHeader(s.title),
              if (s.lead != null) Padding(padding: const EdgeInsets.fromLTRB(4, 0, 4, 6), child: Text(s.lead!, style: small)),
              Panel(children: [
                for (final p in s.points)
                  Padding(
                    padding: const EdgeInsets.fromLTRB(16, 10, 16, 10),
                    child: Row(crossAxisAlignment: CrossAxisAlignment.start, children: [
                      const Padding(padding: EdgeInsets.only(top: 2, right: 10), child: Text('•', style: TextStyle(color: Kc.pink))),
                      Expanded(child: Text(p)),
                    ]),
                  ),
              ]),
            ],
            const SizedBox(height: 16),
          ]),
        ),
        if (!agreed)
          SafeArea(
            top: false,
            child: Padding(
              padding: const EdgeInsets.fromLTRB(16, 8, 16, 12),
              child: SizedBox(
                width: double.infinity,
                height: 52,
                child: FilledButton(
                  onPressed: () {
                    estim!.agreeToSafety();
                    Navigator.of(context).pop(true);
                  },
                  child: const Text('I have read these, understand the risks and accept them'),
                ),
              ),
            ),
          ),
      ]),
    );
  }
}
