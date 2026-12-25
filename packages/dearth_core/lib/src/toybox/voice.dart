
import '../kids/boards.dart';
import 'balance.dart';
import 'biglittle.dart';
import 'busstop.dart';
import 'compare.dart';
import 'cookies.dart';
import 'creature.dart';
import 'creaturecount.dart';
import 'dots.dart';
import 'dressup.dart';
import 'expansion.dart';
import 'fishing.dart';
import 'freeze.dart';
import 'hear.dart';
import 'hop.dart';
import 'ispy.dart';
import 'lettercreature.dart';
import 'lettermonster.dart';
import 'mixer.dart';
import 'race.dart';
import 'rocket.dart';
import 'rounds.dart';
import 'sight.dart';
import 'spell.dart';
import 'storytime.dart';
import 'tower.dart';
import 'voice_clips.dart';
import 'voice_line.dart';
import 'whosthat.dart';
import 'words.dart';
import 'zoo.dart';

// What the Toybox says (SPEC FR-TOY-03). The kitchen frame has no
// text-to-speech, so every line is a clip bundled with the app
// (assets/voice/<id>.mp3), made offline by tool/sounds/voice.py with
// Chatterbox, in a voice designed from a written description (a sunny,
// unhurried music teacher) and not cloned from anyone. The games ask for clips by
// the ids built in voice_clips.dart and voice_line.dart, and the generator reads
// [kVoiceLines] (through packages/dearth_core/tool/voice_lines.dart), so the two
// can't disagree.

/// Text inside [[ ]] is a sound that no spelling gives, written in
/// espeak-style IPA (the letter sounds: "buh", a short "a"). The clip
/// builder's SOUNDS and RESPELL tables turn each span into something the
/// voice says right and fail the build on one they don't know. Consonants are said
/// with a short "uh": alone, a TTS voice slips a vowel in front of them
/// ("sss" comes out "ess").
String _sound(LetterSound l) => '[[${l.sound}]]';

String _cap(String s) => s[0].toUpperCase() + s.substring(1);

const List<String> _numbers = [
  'zero', 'one', 'two', 'three', 'four', 'five', 'six', 'seven', 'eight', 'nine', 'ten', //
  'eleven', 'twelve', 'thirteen', 'fourteen', 'fifteen', 'sixteen', 'seventeen', 'eighteen', 'nineteen', 'twenty',
];

/// [n] (0–100) in words: "fifty-four", "one hundred".
String numberWord(int n) {
  if (n <= 20) return _numbers[n];
  if (n == 100) return 'one hundred';
  const tens = ['', '', 'twenty', 'thirty', 'forty', 'fifty', 'sixty', 'seventy', 'eighty', 'ninety'];
  return n % 10 == 0 ? tens[n ~/ 10] : '${tens[n ~/ 10]}-${_numbers[n % 10]}';
}

/// Where espeak's English (which this voice was trained on) says another
/// word than an American would: a letter Z is "zed", a zebra a "zebb-ra".
/// Accents are fine (the voice says its own vowels); these words aren't.
const Map<String, String> _american = {
  'Z': '[[zˈiː]]',
  'zebra': '[[zˈiːbɹə]]',
  'banana': '[[bɐnˈanə]]',
  'tomato': '[[təmˈeɪtəʊ]]',
  // espeak's "one" rhymes with "on"; the American one rhymes with "sun".
  'one': '[[wˈʌn]]',
};

/// Little words said alone, as a word to read: espeak reads them unstressed
/// ("the" as a quick "thuh", "is" swallowed) or British ("was" with the
/// "o" of "hot"). Stressed, with American vowels.
const Map<String, String> _sightStressed = {
  'and': '[[ˈand]]',
  'are': '[[ˈɑːɹ]]',
  'at': '[[ˈat]]',
  'for': '[[fˈɔːɹ]]',
  'from': '[[fɹˈʌm]]',
  'is': '[[ˈɪz]]',
  'it': '[[ˈɪt]]',
  'she': '[[ʃˈiː]]',
  'the': '[[ðˈʌ]]',
  'to': '[[tˈuː]]',
  'was': '[[wˈʌz]]',
  'we': '[[wˈiː]]',
  'what': '[[wˈʌt]]',
  'with': '[[wˈɪð]]',
  'you': '[[jˈuː]]',
};

final RegExp _americanWord = RegExp('\\b(${_american.keys.join('|')})\\b', caseSensitive: false);

/// [line] with [_american] words in their phonemes (outside [[ ]] only).
String _americanize(String line) => line.splitMapJoin(
      RegExp(r'\[\[.*?\]\]'),
      onMatch: (m) => m[0]!,
      onNonMatch: (text) => text.replaceAllMapped(_americanWord, (m) => _american[m[0]!] ?? _american[m[0]!.toLowerCase()] ?? _american[m[0]!.toUpperCase()] ?? m[0]!),
    );

const Map<String, String> _shapeClues = {
  'round': 'something round',
  'star': 'something shaped like a star',
  'heart': 'something shaped like a heart',
  'triangle': 'something shaped like a triangle',
  'square': 'something square',
};

/// Every clip the Toybox can say, by id, with its words.
final Map<String, String> kVoiceLines = _lines();

Map<String, String> _lines() {
  final lines = <String, String>{};
  for (final w in kWords) {
    lines[w.clip] = '${_cap(w.word)}.';
  }
  for (final l in kLetterSounds) {
    // X's sound ends its words, so they say it: "X. Fox, box."
    lines[letterClip(l.letter)] = l.starts ? '${l.letter}. ${_sound(l)}, ${_sound(l)}, ${l.words.first}.' : '${l.letter}. ${_cap(l.words.join(', '))}.';
    lines[findLetterClip(l.letter)] = 'Can you find... the letter ${l.letter}?';
    lines[letterNameClip(l.letter)] = '${l.letter}.';
    if (!l.starts) continue;
    for (final word in l.words) {
      final w = wordNamed(word);
      lines[firstSoundClip(w)] = '${_cap(word)}. Which letter does $word start with?';
      lines[firstSoundHintClip(w)] = '${_sound(l)}, ${_sound(l)}, $word.';
    }
  }
  for (final f in kRhymes) {
    lines[rhymeAskClip(f.anchor)] = '${_cap(f.anchor.word)}. What rhymes with ${f.anchor.word}?';
    for (final m in f.words.skip(1)) {
      lines[rhymeYesClip(f.anchor, wordNamed(m))] = '${_cap(f.anchor.word)}, $m. They rhyme!';
    }
  }
  const spy = 'I spy, with my little eye...';
  for (final c in kSpyColors) {
    lines[spyClip(SpyClue.color, c)] = '$spy something $c!';
  }
  for (final s in kSpyShapes) {
    lines[spyClip(SpyClue.shape, s)] = '$spy ${_shapeClues[s]}!';
  }
  for (final w in kWords) {
    final it = 'The ${w.word} ${const {'jeans', 'grapes'}.contains(w.word) ? 'are' : 'is'}';
    if (w.color case final c?) lines[spyYesClip(SpyClue.color, w)] = '$it $c!';
    if (w.shape case final s?) {
      lines[spyYesClip(SpyClue.shape, w)] = switch (s) {
        'round' || 'square' => '$it $s!',
        // The star and the heart are what they're shaped like.
        _ when s == w.word => "It's a $s!",
        _ => '$it a $s!',
      };
    }
  }
  for (final l in kLetterSounds.where((l) => l.starts)) {
    lines[spyClip(SpyClue.letter, l.letter)] = '$spy something that starts with ${l.letter}. ${_sound(l)}!';
  }
  // To a hundred: Hundred Square asks for any of them.
  for (var n = 0; n <= 100; n++) {
    lines[numberClip(n)] = '${_cap(numberWord(n))}.';
  }
  for (var n = 1; n <= 100; n++) {
    lines[findNumberClip(n)] = 'Can you find... the number ${numberWord(n)}?';
  }
  lines[VoiceLine.hundredHiding] = "It's hiding! Where does it go?";
  lines[countClip(0)] = 'Zero. Nothing at all!';
  for (var n = 1; n <= 10; n++) {
    lines[countClip(n)] = '${_cap(_numbers.sublist(1, n + 1).join(', '))}.';
  }
  lines[VoiceLine.lettersHear] = 'Tap a letter, and hear its sound!';
  lines[VoiceLine.traceLines] = 'Start at the green dot, and follow the arrows!';
  lines[VoiceLine.traceName] = "Let's write your name!";
  lines[VoiceLine.traceNameDone] = 'You wrote your name!';
  lines[VoiceLine.breatheTap] = "Tap the balloon, and let's breathe!";
  lines[VoiceLine.breatheStart] = "Let's take slow, big breaths, with your buddy.";
  lines[VoiceLine.breatheIn] = 'Breathe in, and smell the flower.';
  lines[VoiceLine.breatheOut] = 'And blow out the candle.';
  lines[VoiceLine.breatheDone] = 'Well done. Your body feels calm.';
  lines[VoiceLine.makeCreature] = "Let's make... a silly creature!";
  for (final name in kCreatureNames) {
    lines[creatureNameClip(name)] = "I'm a $name!";
  }
  for (final MapEntry(key: part, value: words) in kCreaturePartWords.entries) {
    for (var i = 0; i < words.length; i++) {
      lines[creaturePartClip(part, i)] = '${_cap(words[i])}!';
    }
  }
  for (final c in kCreaturePaints) {
    lines[colorClip(c)] = '${_cap(c)}!';
  }
  lines[VoiceLine.dotsNumbers] = 'Join the dots! Start at one.';
  // Alone, "A" is read as the word "a".
  lines[VoiceLine.dotsLetters] = 'Join the dots! Start at [[ˈeɪ]].';
  for (final p in kDotPictures) {
    lines[dotsDoneClip(p)] = "It's ${p.phrase}!";
  }
  lines[VoiceLine.bigLittleStart] = 'Help the little letters find their big letters!';
  lines[VoiceLine.bigLittleDone] = 'You found them all!';
  for (final l in [...kLookAlikeLetters, ...kDifferentLetters, ...kMirrorLetters]) {
    lines[bigLittleClip(l)] = 'Big ${l.toUpperCase()}, little $l.';
  }
  for (final l in kSpellLetters.split('')) {
    lines[soundClip(l)] = '${_sound(letterSound(l))}.';
  }
  for (final d in kDigraphs) {
    final sound = '[[${d.sound}]]';
    lines[soundClip(d.letters)] = '$sound.';
    lines[hearYesClip(d.letters)] = '${d.letters.toUpperCase().split('').join(', ')}. $sound, $sound, ${d.word}.';
  }
  for (final a in kHearAnswers) {
    final sound = a.length == 1 ? _sound(letterSound(a)) : '[[${digraphOf(a)!.sound}]]';
    lines[hearAskClip(a)] = a.length == 1 ? 'Which letter says $sound?' : 'Which letters say $sound?';
  }
  for (final w in kSightWords) {
    final two = w.contains(' ');
    final said = _sightStressed[w];
    lines[sightAskClip(w)] = 'Find the word${two ? 's' : ''}: ${said ?? w}.';
    lines[sightWordClip(w)] = '${said ?? _cap(w)}.';
  }
  lines[VoiceLine.balanceAsk] = 'Which side has more?';
  lines[VoiceLine.balanceFewer] = 'Which side has fewer?';
  lines[VoiceLine.balanceBuild] = 'Put on bananas until it balances!';
  lines[VoiceLine.balanceEven] = 'It balances!';
  for (final (more, fewer) in kBalancePairs) {
    lines[balanceMoreClip(more, fewer)] = '${_cap(_numbers[more])} is more than ${_numbers[fewer]}.';
  }
  lines[compareAskClip(CompareAsk.more)] = 'Which bus has more kids?';
  lines[compareAskClip(CompareAsk.fewer)] = 'Which bus has fewer kids?';
  lines[compareAskClip(CompareAsk.order)] = 'Line up the buses. Fewest kids first!';
  lines[compareYesClip(CompareAsk.more)] = 'That bus has more kids!';
  lines[compareYesClip(CompareAsk.fewer)] = 'That bus has fewer kids!';
  lines[compareYesClip(CompareAsk.order)] = 'All lined up, from fewest to most!';
  lines[zooAskClip(ZooMode.own)] = 'Find your name!';
  lines[zooAskClip(ZooMode.family)] = 'Find the name I spell.';
  lines[zooAskClip(ZooMode.build)] = "Let's spell a name, letter by letter!";
  lines[zooYesClip(ZooMode.own)] = "That's your name! Thank you!";
  lines[zooYesClip(ZooMode.family)] = 'Thank you!';
  lines[zooYesClip(ZooMode.build)] = 'You spelled it! Thank you!';
  lines[VoiceLine.tallyStart] = 'Make a mark for each bunny!';
  lines[VoiceLine.tallyFive] = "Five bunnies already! Let's count on.";
  lines[VoiceLine.tallyTap] = 'Tap the board for the bunny.';
  lines[VoiceLine.tallyAsk] = 'How many marks?';
  for (var n = 1; n <= 15; n++) {
    lines[tallyBunniesClip(n)] = '${_cap(numberWord(n))} bunn${n == 1 ? 'y' : 'ies'}!';
  }
  lines[VoiceLine.freezeStart] = "Let's dance! When the music stops, freeze!";
  lines[VoiceLine.freezeStop] = 'Freeze!';
  lines[VoiceLine.freezeGo] = 'Dance!';
  lines[VoiceLine.freezeDone] = 'Great dancing!';
  for (final a in FreezeAnimal.values) {
    lines[freezeAnimalClip(a)] = a.line;
  }
  lines[VoiceLine.seqStart] = 'Tap the squares to make music!';
  for (final w in DressWeather.values) {
    lines[dressDayClip(w, pretend: false)] = '${w.line} What should Buddy wear?';
    lines[dressDayClip(w, pretend: true)] = "Let's pretend ${w.line.replaceFirst("It's", "it's").replaceFirst(' today', '')} What should Buddy wear?";
  }
  lines[dressSlotClip(DressSlot.top)] = 'What should Buddy wear on top?';
  lines[dressSlotClip(DressSlot.legs)] = 'And on the legs?';
  lines[dressSlotClip(DressSlot.feet)] = 'What shoes?';
  lines[dressSlotClip(DressSlot.extra)] = 'One more thing!';
  for (final i in DressItem.values) {
    lines[dressItemClip(i)] = i.line;
  }
  lines[VoiceLine.dressDone] = 'Ready to go outside!';
  for (final MapEntry(key: key, value: word) in kWhoWords.entries) {
    lines['who_$key'] = "Where's $word?";
    lines[whoThatsClip('who_$key')] = "That's $word!";
  }
  lines['who_you'] = 'Where are you?';
  lines['who_doggy'] = "Where's the doggy?";
  lines['who_kitty'] = "Where's the kitty?";
  lines[whoThatsClip('who_doggy')] = "That's the doggy!";
  lines[whoThatsClip('who_kitty')] = "That's the kitty!";
  for (final story in kStoryBooks) {
    lines[story.titleClip] = '${story.title}.';
    for (final (i, page) in story.pages.indexed) {
      lines[story.pageClip(i)] = page.text;
    }
  }
  lines[VoiceLine.storyPick] = 'Pick a story!';
  lines[VoiceLine.storyEnd] = 'The end!';
  lines[VoiceLine.whoYes] = 'Yes! You found them!';
  lines[VoiceLine.whoYesYou] = "That's you!";
  for (var n = 1; n <= kCookiePlate; n++) {
    final cookies = '${numberWord(n)} cookie${n == 1 ? '' : 's'}';
    lines[cookieAskClip(n)] = 'I want... $cookies!';
    lines[cookieYumClip(n)] = '${_cap(cookies)}! Yum, yum!';
    lines[cookieMoreClip(n)] = 'More, please! I want ${numberWord(n)}.';
    lines[cookieFewerClip(n)] = 'Too many! I want ${numberWord(n)}.';
  }
  for (final p in CountPart.values) {
    final (one, many) = kCountPartWords[p]!;
    String words(int n) => n == 1 ? 'one $one' : '${numberWord(n)} $many';
    for (var n = 1; n <= kCountPartMax[p]!; n++) {
      lines[ccountAskClip(p, n)] = 'Give it ${words(n)}!';
      lines[ccountYayClip(p, n)] = 'Yay! ${_cap(words(n))}!';
    }
    for (var n = 1; n <= 4; n++) {
      lines[ccountAndClip(p, n)] = 'And ${words(n)}!';
    }
    lines[ccountManyClip(p)] = 'Give it this many $many!';
    lines[ccountMoreClip(p)] = 'More $many, please!';
    lines[ccountFewerClip(p)] = 'Too many $many!';
  }
  lines[VoiceLine.ccountDance] = 'Then make it dance!';
  for (var n = 1; n <= 10; n++) {
    final treats = '${numberWord(n)} treat${n == 1 ? '' : 's'}';
    lines[snackWantClip(n)] = '${_cap(treats)}, please!';
    lines[snackThatsClip(n)] = "That's ${numberWord(n)}!";
    lines[snackYumClip(n)] = '${_cap(numberWord(n))}! Yum!';
  }
  lines[VoiceLine.snackLook] = 'Quick, look!';
  for (var n = 1; n <= 10; n++) {
    final fingers = '${numberWord(n)} finger${n == 1 ? '' : 's'}';
    lines[fingersShowClip(n)] = 'Show me $fingers!';
    lines[fingersYayClip(n)] = '${_cap(fingers)}!';
  }
  for (var n = 6; n <= 10; n++) {
    lines[fingersMakeClip(n)] = 'Five and ${numberWord(n - 5)} more make ${numberWord(n)}!';
  }
  lines[VoiceLine.fingersMore] = 'More fingers!';
  lines[VoiceLine.fingersFewer] = 'Too many fingers!';
  lines[VoiceLine.fingersFive] = 'Five! A whole hand!';
  lines[VoiceLine.fingersWhich] = 'How many fingers?';
  lines[VoiceLine.fingersHighFive] = 'Then give me a high five!';
  for (var place = 1; place <= 5; place++) {
    lines[raceAskClip(place)] = 'Who came ${ordinalWord(place)}?';
    lines[raceCameClip(place)] = 'I came ${ordinalWord(place)}!';
    lines[racePlaceClip(place)] = '${_cap(ordinalWord(place))} place!';
  }
  lines[raceAskClip(0)] = 'Who came last?';
  lines[VoiceLine.raceGo] = 'Ready, set, go!';
  for (var n = 1; n <= 20; n++) {
    lines[beadsShowClip(n)] = 'Show ${numberWord(n)}!';
    lines[beadsYayClip(n)] = switch (n) {
      <= 5 => '${_cap(numberWord(n))}!',
      <= 9 => 'Five and ${numberWord(n - 5)} make ${numberWord(n)}!',
      10 => 'Ten! A whole row!',
      <= 19 => 'Ten and ${numberWord(n - 10)} make ${numberWord(n)}!',
      _ => 'Twenty! Two whole rows!',
    };
  }
  lines[VoiceLine.beadsMore] = 'More beads, please!';
  lines[VoiceLine.beadsFewer] = 'Too many beads!';
  lines[VoiceLine.beadsWhich] = 'How many beads?';
  for (var n = 1; n <= 6; n++) {
    lines[shareEachClip(n)] = '${_cap(numberWord(n))} each! Fair and square!';
  }
  lines[VoiceLine.shareAsk] = 'Share the cupcakes so everyone has the same!';
  lines[VoiceLine.shareFewer] = 'Hey! I have fewer!';
  lines[VoiceLine.shareMore] = 'There are more to share!';
  lines[VoiceLine.shareLeft] = 'One left over, for later!';
  for (final l in kLetterSounds) {
    lines[letterMonsterAskClip(LetterMonsterRound(LetterMonsterAsk.name, l.letter, [l.letter]))] = 'I want... the letter ${l.letter}!';
    if (l.starts) lines[letterMonsterAskClip(LetterMonsterRound(LetterMonsterAsk.sound, l.letter, [l.letter]))] = 'I want the letter that says ${_sound(l)}!';
  }
  for (var n = 1; n <= kBusStopMax; n++) {
    lines[busStartClip(n)] = n == 1 ? '${_cap(numberWord(n))} kid is on the bus.' : '${_cap(numberWord(n))} kids are on the bus.';
    lines[busNowClip(n)] = '${_cap(numberWord(n))} kid${n == 1 ? '' : 's'} on the bus!';
  }
  for (var n = 1; n <= 4; n++) {
    lines[busOnClip(n)] = n == 1 ? 'One more gets on!' : '${_cap(numberWord(n))} more get on!';
  }
  for (var n = 1; n <= 3; n++) {
    lines[busOffClip(n)] = n == 1 ? 'One gets off!' : '${_cap(numberWord(n))} get off!';
  }
  lines[VoiceLine.busStopAsk] = 'How many kids are on the bus now?';
  for (final n in kRocketStarts) {
    lines[rocketStartClip(n)] = 'Count down from ${numberWord(n)}!';
  }
  lines[VoiceLine.rocketBlastOff] = 'Zero! Blast off!';
  lines[VoiceLine.trainNext] = 'What comes next?';
  lines[VoiceLine.trainMissing] = 'Which letter is missing?';
  lines[VoiceLine.trainGo] = 'All aboard! Choo choo!';
  lines[VoiceLine.castleStart] = 'Everyone is asleep! Tap the windows to wake them up!';
  lines[VoiceLine.castleDone] = 'Good morning, castle! Everyone is awake!';
  lines[VoiceLine.caterpillarStart] = 'The caterpillar is hungry! Tap the red apple, and count!';
  lines[VoiceLine.caterpillarNext] = 'What number comes next?';
  lines[VoiceLine.caterpillarMissing] = 'Which number is missing?';
  lines[VoiceLine.caterpillarTens] = "Let's count by tens!";
  lines[VoiceLine.caterpillarDone] = 'Look! It turned into a butterfly!';
  lines[VoiceLine.mixerStart] = "Let's mix colors! Tap two paints, and see what they make!";
  lines[VoiceLine.mixerDone] = 'Look! You painted... the whole rainbow!';
  for (final c in MixColor.values) {
    lines[mixMakesClip(c)] = '${_cap(c.a.name)} and ${c.b.name} make... ${c.words}!';
    if (c == MixColor.cream) continue; // poured, never asked for
    lines[mixAskClip(c)] = 'Can you make... ${c.words}?';
    lines[mixGuessClip(c)] = 'What do ${c.a.name} and ${c.b.name} make?';
  }
  const lcAsk = {
    CreaturePart.body: 'a body that starts',
    CreaturePart.face: 'eyes that start',
    CreaturePart.top: 'something for the top that starts',
    CreaturePart.legs: 'legs that start',
    CreaturePart.arms: 'arms that start',
    CreaturePart.tail: 'a tail that starts',
  };
  for (final MapEntry(key: part, value: keys) in kCreatureSounds.entries) {
    for (final (option, word, letter) in keys) {
      final sound = _sound(letterSound(letter));
      lines[letterCreatureAskClip(LetterCreatureStep(part, option, [option]))] = 'Find ${lcAsk[part]} with $sound!';
      lines[letterCreatureYesClip(part, option)] = '$sound, $sound, $word!';
    }
  }
  lines['fish_biggest'] = 'Catch the biggest number!';
  lines['fish_five'] = 'Catch two fish that make five!';
  for (final (a, b) in kFivePairs) {
    lines[fishPairClip(a, b)] = '${_cap(numberWord(a))} and ${numberWord(b)} make five!';
  }
  lines[VoiceLine.cookiesBell] = 'Then ring the bell!';
  lines[VoiceLine.spellMissing] = 'Which sound is missing?';
  lines[VoiceLine.spellBuild] = "Let's build it, sound by sound!";
  for (var n = 0; n <= 20; n++) {
    lines[hopAskClip(HopRound(HopMode.find, 11, n == 0 ? 1 : 0, n))] = 'Hop to ${numberWord(n)}!';
  }
  for (var n = 0; n <= 9; n++) {
    lines[hopAskClip(HopRound(HopMode.oneMore, 11, n, n + 1))] = 'One more than ${_numbers[n]}!';
  }
  for (var n = 1; n <= 10; n++) {
    lines[hopAskClip(HopRound(HopMode.oneLess, 11, n, n - 1))] = 'One less than ${_numbers[n]}!';
  }
  for (final (from, more) in kHopSums) {
    lines[hopAskClip(HopRound(HopMode.add, 11, from, from + more))] = '${_cap(_numbers[from])} and ${_numbers[more]} more!';
  }
  // The first games' voices.
  lines[VoiceLine.countingStart] = 'Tap each bud, and count!';
  lines[VoiceLine.countingAsk] = 'How many flowers?';
  // Past ten: Counting Garden, Frog Hop and Tallies reach the teens.
  for (var n = 1; n <= 15; n++) {
    lines[countingYesClip(n)] = '${_cap(numberWord(n))} flower${n == 1 ? '' : 's'}!';
  }
  const kindWords = {'fruit': 'fruit', 'vegetable': 'vegetables', 'treat': 'treats'};
  for (final r in kMonsterRules) {
    final kind = kindWords[r.kind];
    final what = [?r.color, if (r.round == true) 'round'].join(', ');
    lines[monsterRuleClip(r)] = kind == null ? 'I only eat $what food!' : (what.isEmpty ? 'I only eat $kind!' : 'I only eat $what $kind!');
  }
  lines[VoiceLine.monsterYum] = 'Yum, yum!';
  lines[VoiceLine.monsterNo] = 'No, thank you!';
  lines[VoiceLine.monsterFull] = "I'm full! Thank you!";
  lines[VoiceLine.oddAsk] = "Which one doesn't belong?";
  lines[oddYesClip('color')] = 'Yes! That one is a different color!';
  lines[oddYesClip('shape')] = 'Yes! That one is a different shape!';
  lines[oddYesClip('kind')] = "Yes! That one isn't like the others!";
  lines[oddYesClip('use')] = "Yes! That one doesn't go with the others!";
  lines[VoiceLine.patternsGap] = 'Which one is missing?';
  lines[VoiceLine.patternsTower] = 'Which tower comes next?';
  lines[VoiceLine.patternsYes] = 'You found the pattern!';
  lines[VoiceLine.shadowsAsk] = 'Put each picture on its shadow!';
  lines[VoiceLine.sizesAsk] = 'Tap the smallest one first!';
  lines[VoiceLine.sizesDone] = 'Small, bigger, biggest!';
  lines[VoiceLine.sizesBiggest] = 'Tap the biggest one first!';
  lines[VoiceLine.sizesBiggestDone] = 'Big, smaller, smallest!';
  lines[VoiceLine.sudokuAsk] = 'Which fruit goes in the empty box?';
  lines[VoiceLine.sudokuRule] = 'Every row needs one of each fruit.';
  lines[VoiceLine.sudokuDone] = 'Every row has one of each!';
  lines[VoiceLine.sudokuAskAny] = 'What goes in the empty box?';
  lines[VoiceLine.sudokuRuleAny] = 'Every row needs one of each.';
  lines[VoiceLine.storiesFirst] = 'What happens first?';
  for (var i = 0; i < kStoryTellings.length; i++) {
    lines[storyTellingClip(i)] = kStoryTellings[i];
  }
  for (final w in kStoryWords.values) {
    if (!kWordsByName.containsKey(w)) lines['card_${voiceSlug(w)}'] = '${_cap(w)}.';
  }
  lines[VoiceLine.diffAsk] = "What's different in this picture?";
  lines[VoiceLine.mazeAsk] = 'Help your buddy get home!';
  lines[VoiceLine.mazeDone] = 'Home, sweet home!';
  lines[VoiceLine.coloringAsk] = 'Pick a color, then tap to paint!';
  lines[VoiceLine.coloringDone] = 'What a beautiful picture!';
  lines[VoiceLine.jigsawAsk] = 'Put the puzzle together!';
  lines[VoiceLine.jigsawDone] = 'You did it! Look at the picture!';
  lines[VoiceLine.paintStart] = "Let's paint! Pick a color.";
  for (final MapEntry(key: crayon, value: words) in kCrayonWords.entries) {
    lines[colorClip(crayon)] = '${_cap(words)}!';
  }
  lines[VoiceLine.farmWho] = 'Who says this?';
  for (final a in kFarmAnimals) {
    lines.putIfAbsent(farmNameClip(a), () => '${a.name}.');
    lines[farmAskClip(a)] = "Where's the ${a.name.toLowerCase()}?";
    lines[farmYesClip(a)] = 'Yes! The ${a.name.toLowerCase()} says ${a.says.toLowerCase()}';
  }
  lines[VoiceLine.memoryAsk] = 'Find two that match!';
  lines[VoiceLine.memoryMatch] = 'A match!';
  lines[VoiceLine.shapesAsk] = 'Put each shape in its hole!';
  for (final shape in ToyShape.values) {
    lines[shapeNameClip(shape)] = '${_cap(shape.name)}!';
  }
  lines[VoiceLine.bubblesStart] = 'Pop the bubbles!';
  for (final c in const ['blue', 'red', 'yellow', 'green', 'purple']) {
    lines[bubblesCallClip(c)] = 'Pop the $c bubbles!';
  }
  lines[VoiceLine.musicStart] = "Let's make music!";
  lines[VoiceLine.musicLights] = 'Follow the lights!';
  lines[VoiceLine.musicEcho] = 'Listen, then play it back!';
  lines[VoiceLine.musicTurn] = 'Your turn!';
  lines[VoiceLine.musicYes] = 'You played it!';
  // The fourth set.
  lines[VoiceLine.diceRoll] = 'Tap the dice to roll it!';
  lines[VoiceLine.diceAgain] = 'Roll again!';
  lines[VoiceLine.diceLadder] = 'A ladder! Up, up, up!';
  lines[VoiceLine.diceSlide] = 'A slide! Wheee!';
  lines[VoiceLine.diceCake] = 'You made it to the cake! Yum!';
  for (var n = 1; n <= 6; n++) {
    lines[diceHopClip(n)] = '${_cap(numberWord(n))}! Hop ${numberWord(n)} ${n == 1 ? 'time' : 'times'}!';
    lines[diceLandClip(n)] = '${_cap(numberWord(n))}! Where will you land?';
  }
  for (var a = 1; a <= 3; a++) {
    for (var b = 1; b <= 3; b++) {
      lines[diceTwoClip(a, b)] = '${_cap(numberWord(a))} and ${numberWord(b)} make ${numberWord(a + b)}! Hop ${numberWord(a + b)} times!';
    }
  }
  for (var n = 1; n <= kTowerMax; n++) {
    final tall = '${numberWord(n)} block${n == 1 ? '' : 's'} tall';
    lines[towerBuildClip(n)] = 'Build a tower $tall!';
    lines[towerYesClip(n)] = '${_cap(tall)}! Up you go, giraffe!';
  }
  lines[VoiceLine.towerMatch] = 'Make your tower as tall as the red one!';
  lines[VoiceLine.towerMore] = 'Make your tower one block taller than the red one!';
  lines[VoiceLine.towerLess] = 'Make your tower one block shorter than the red one!';
  lines[VoiceLine.towerShort] = 'Not tall enough yet! More blocks, please.';
  lines[VoiceLine.towerTall] = 'Too tall! Tap the top block to take it off.';
  lines[VoiceLine.towerCrash] = 'Uh oh! Crash!';
  lines[VoiceLine.drumAlong] = "Let's count the beats together!";
  lines[VoiceLine.drumWatch] = 'Watch the drum, and count the beats!';
  lines[VoiceLine.drumHidden] = 'Shh! Listen, and count the beats!';
  lines[VoiceLine.drumAsk] = 'How many beats?';
  for (var n = 1; n <= 5; n++) {
    lines[drumPlayClip(n)] = 'Play ${numberWord(n)} ${n == 1 ? 'beat' : 'beats'} on the drum!';
  }
  for (var n = 1; n <= 6; n++) {
    lines[drumYesClip(n)] = '${_cap(numberWord(n))} ${n == 1 ? 'beat' : 'beats'}!';
  }
  for (var n = 1; n <= 9; n++) {
    lines[drumWasClip(n)] = 'That was ${numberWord(n)} ${n == 1 ? 'beat' : 'beats'}.';
  }
  lines[VoiceLine.peekHide] = 'Hide and seek! Some friends are hiding!';
  lines[VoiceLine.peekAsk] = 'How many are hiding?';
  lines[VoiceLine.peekBoo] = 'Peekaboo!';
  for (var n = 2; n <= 10; n++) {
    lines[peekPlayClip(n)] = '${_cap(numberWord(n))} friends are playing!';
  }
  for (var n = 3; n <= 8; n++) {
    lines[peekSignClip(n)] = 'There are ${numberWord(n)} friends. How many are hiding?';
  }
  for (var n = 1; n <= 10; n++) {
    lines[peekYesClip(n)] = n == 1 ? 'One was hiding!' : '${_cap(numberWord(n))} were hiding!';
  }
  lines[VoiceLine.twoMinutes] = 'Two more minutes!';
  lines[VoiceLine.sleeping] = 'The Toybox is sleeping. See you next time!';
  // First–Then and choice boards (SPEC FR-KID-09/10): the Kids screen speaks too.
  lines.addAll(boardVoiceLines());
  return lines.map((id, line) => MapEntry(id, _americanize(line)));
}
