import 'dart:math';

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
import 'voice_lengths.g.dart';
import 'whosthat.dart';
import 'words.dart';
import 'zoo.dart';

// What the Toybox says (SPEC FR-TOY-03). The kitchen frame has no
// text-to-speech, so every line is a clip bundled with the app
// (assets/voice/<id>.mp3), made offline by tool/sounds/voice.py with
// Chatterbox, in a voice designed from a written description (a sunny,
// unhurried music teacher) and not cloned from anyone. The games ask for clips by
// the ids built here, and the generator reads [kVoiceLines] (through
// packages/dearth_core/tool/voice_lines.dart), so the two can't disagree.

/// Text inside [[ ]] is a sound that no spelling gives, written in
/// espeak-style IPA (the letter sounds: "buh", a short "a"). The clip
/// builder's SOUNDS and RESPELL tables turn each span into something the
/// voice says right and fail the build on one they don't know. Consonants are said
/// with a short "uh": alone, a TTS voice slips a vowel in front of them
/// ("sss" comes out "ess").
String _sound(LetterSound l) => '[[${l.sound}]]';

String _cap(String s) => s[0].toUpperCase() + s.substring(1);

/// "B. Buh, buh, ball.": the letter, its sound twice and its picture.
String letterClip(String letter) => 'letter_${letter.toLowerCase()}';

/// "Can you find... the letter B?"
String findLetterClip(String letter) => 'find_${letter.toLowerCase()}';

/// Just the letter's name: "B."
String letterNameClip(String letter) => 'name_${letter.toLowerCase()}';

/// "Bee. Which letter does bee start with?"
String firstSoundClip(PictureWord w) => 'first_${voiceSlug(w.word)}';

/// "Buh, buh, bee.": the first sound, as a hint.
String firstSoundHintClip(PictureWord w) => 'hint_${voiceSlug(w.word)}';

/// "Cat. What rhymes with cat?"
String rhymeAskClip(PictureWord anchor) => 'rhyme_${voiceSlug(anchor.word)}';

/// "Cat, hat. They rhyme!"
String rhymeYesClip(PictureWord anchor, PictureWord match) => 'rhymes_${voiceSlug(anchor.word)}_${voiceSlug(match.word)}';

/// "I spy, with my little eye... something yellow!"
String spyClip(SpyClue clue, String value) => 'spy_${clue.name}_${voiceSlug(value)}';

/// Why [w] is the one: "The banana is yellow!", "The cookie is round!",
/// "Buh, buh, ball."
String spyYesClip(SpyClue clue, PictureWord w) => clue == SpyClue.letter ? firstSoundHintClip(w) : 'spy_yes_${clue.name}_${voiceSlug(w.word)}';

/// How long to wait after starting [clip] before the next line, so it
/// isn't cut off (a new clip stops the one before): its length plus a
/// breath, and never less than [atLeast]. A line whose clip hasn't been
/// made yet counts as two seconds. A list read in one go (the alphabet)
/// takes a shorter [breath].
Duration afterVoice(String clip, {Duration atLeast = Duration.zero, Duration breath = const Duration(milliseconds: 350)}) {
  final d = Duration(milliseconds: kVoiceMs[clip] ?? 2000) + breath;
  return d > atLeast ? d : atLeast;
}

/// "Big C, little c."
String bigLittleClip(String letter) => 'biglittle_${letter.toLowerCase()}';

/// What Frog Hop asks: "Hop to six!", "One more than four!", "One less
/// than four!", "Three and two more!".
String hopAskClip(HopRound r) => switch (r.mode) {
      HopMode.find => 'hop_to_${r.target}',
      HopMode.oneMore => 'hop_more_${r.from}',
      HopMode.oneLess => 'hop_less_${r.from}',
      HopMode.add => 'hop_add_${r.from}_${r.hops}',
    };

/// A letter's sound alone, as a tile says it: "Buh." Two letters that make
/// one sound (sh) have one too.
String soundClip(String letter) => 'sound_${letter.toLowerCase()}';

/// "Which letter says mmm?", "Which letters say shh?"
String hearAskClip(String answer) => 'hear_$answer';

/// The answer's reward: [letterClip] for a letter ("M. Muh, muh, monkey."),
/// and for two letters "S, H. Shuh, shuh, shell."
String hearYesClip(String answer) => answer.length == 1 ? letterClip(answer) : 'digraph_$answer';

/// "Find the word: go.", "Find the words: the bus."
String sightAskClip(String word) => 'sight_find_${sightSlug(word)}';

/// The word read out: "Go."
String sightWordClip(String word) => 'sight_${sightSlug(word)}';

/// "Which side has more?", "Which side has fewer?", "Put on bananas until it
/// balances!"
String balanceAskClip(BalanceAsk ask) => switch (ask) { BalanceAsk.more => VoiceLine.balanceAsk, BalanceAsk.fewer => VoiceLine.balanceFewer, BalanceAsk.build => VoiceLine.balanceBuild };

/// "Five is more than three."
String balanceMoreClip(int more, int fewer) => 'balance_${more}_$fewer';

/// "Which bus has more kids?", "Which bus has fewer kids?", "Line up the
/// buses. Fewest kids first!"
String compareAskClip(CompareAsk ask) => 'compare_ask_${ask.name}';

/// Said after the bus's number: "That bus has more kids!", "That bus has
/// fewer kids!", "All lined up, from fewest to most!"
String compareYesClip(CompareAsk ask) => 'compare_yes_${ask.name}';

/// "Find your name!", "Find the name I spell.", "Let's spell a name, letter
/// by letter!" Names are the family's own, so the voice spells them
/// ([zooSpellClips]) rather than saying them.
String zooAskClip(ZooMode mode) => 'zoo_ask_${mode.name}';

/// When the animal gets its card: "That's your name! Thank you!", "Thank
/// you!", "You spelled it! Thank you!"
String zooYesClip(ZooMode mode) => 'zoo_yes_${mode.name}';

/// [name] spelled out, one letter-name clip a letter.
List<String> zooSpellClips(String name) => [for (final l in name.split('')) letterNameClip(l)];

/// A finished count of bunnies: "One bunny!", "Seven bunnies!"
String tallyBunniesClip(int n) => 'tally_$n';

/// "It's snowy today! What should Buddy wear?" (or, with no forecast,
/// "Let's pretend it's snowy! What should Buddy wear?").
String dressDayClip(DressWeather w, {required bool pretend}) => 'dress_${pretend ? 'pretend' : 'day'}_${w.name}';

/// "What should Buddy wear on top?", "And on the legs?", "What shoes?",
/// "One more thing!"
String dressSlotClip(DressSlot slot) => 'dress_slot_${slot.name}';

/// The item's name when picked: "Boots!", "A sun hat!"
String dressItemClip(DressItem item) => 'dress_item_${item.name}';

/// "Dance like a frog!", "Hop like a bunny!"
String freezeAnimalClip(FreezeAnimal a) => 'freeze_${a.name}';

/// Cookie Count's monster: "I want... five cookies!"
String cookieAskClip(int n) => 'cookies_ask_$n';

/// When the plate is right: "Five cookies! Yum, yum!"
String cookieYumClip(int n) => 'cookies_yum_$n';

/// Too few on the plate: "More, please! I want five."
String cookieMoreClip(int n) => 'cookies_more_$n';

/// Too many: "Too many! I want five."
String cookieFewerClip(int n) => 'cookies_fewer_$n';

/// Creature Count: "Give it three eyes!"
String ccountAskClip(CountPart p, int n) => 'ccount_ask_${p.name}_$n';

/// The second part at level 3: "And two legs!"
String ccountAndClip(CountPart p, int n) => 'ccount_and_${p.name}_$n';

/// Level 4: "Give it this many spots!"
String ccountManyClip(CountPart p) => 'ccount_many_${p.name}';

/// Too few: "More eyes, please!"
String ccountMoreClip(CountPart p) => 'ccount_more_${p.name}';

/// Too many: "Too many eyes!"
String ccountFewerClip(CountPart p) => 'ccount_fewer_${p.name}';

/// Right: "Yay! Three eyes!"
String ccountYayClip(CountPart p, int n) => 'ccount_yay_${p.name}_$n';

/// Snack Snap: "Four treats, please!" / "One treat, please!"
String snackWantClip(int n) => 'snack_want_$n';

/// A wrong plate: "That's three!"
String snackThatsClip(int n) => 'snack_thats_$n';

/// Right: "Four! Yum!"
String snackYumClip(int n) => 'snack_yum_$n';

/// Finger Count: "Show me three fingers!" / "Show me one finger!"
String fingersShowClip(int n) => 'fingers_show_$n';

/// Right: "Three fingers!" / "One finger!"
String fingersYayClip(int n) => 'fingers_yay_$n';

/// 6–10: "Five and three more make eight!"
String fingersMakeClip(int n) => 'fingers_make_$n';

/// Animal Race: "Who came first?" … "Who came fifth?", "Who came last?"
String raceAskClip(int place) => 'race_ask_${place == 0 ? 'last' : place}';

/// A wrong animal: "I came third!"
String raceCameClip(int place) => 'race_came_$place';

/// A ribbon pins on: "First place!"
String racePlaceClip(int place) => 'race_place_$place';

/// Bead Slider: "Show seven!"
String beadsShowClip(int n) => 'beads_show_$n';

/// Right: "Five and two make seven!" / "Ten and four make fourteen!"
String beadsYayClip(int n) => 'beads_yay_$n';

/// Fair Share: "Three each! Fair and square!"
String shareEachClip(int n) => 'share_each_$n';

/// What Letter Monster wants: "I want... the letter B!", "I want the letter
/// that says buh!", or a picture's first sound ([firstSoundClip]).
String letterMonsterAskClip(LetterMonsterRound r) => switch (r.ask) {
      LetterMonsterAsk.name || LetterMonsterAsk.small => 'lmon_want_${r.letter.toLowerCase()}',
      LetterMonsterAsk.sound => 'lmon_says_${r.letter.toLowerCase()}',
      LetterMonsterAsk.picture => firstSoundClip(r.word!),
    };

/// The bus pulls in: "Three kids are on the bus."
String busStartClip(int n) => 'busstop_start_$n';

/// "Two more get on!"
String busOnClip(int n) => 'busstop_on_$n';

/// "Two get off!"
String busOffClip(int n) => 'busstop_off_$n';

/// The answer: "Five kids on the bus!"
String busNowClip(int n) => 'busstop_now_$n';

/// "Count down from ten!"
String rocketStartClip(int n) => 'rocket_from_$n';

/// What Number Fishing asks: "Can you find... the number seven?", "Catch the biggest
/// number!", "Catch two fish that make five!"
String fishAskClip(FishRound r) => switch (r.ask) {
      FishAsk.find => findNumberClip(r.target!),
      FishAsk.biggest => 'fish_biggest',
      FishAsk.makeFive => 'fish_five',
    };

/// A pair that makes five, caught: "Two and three make five!"
String fishPairClip(int a, int b) => 'fish_pair_${min(a, b)}';

/// What Letter Creatures asks: "Find a body that starts with rrr!"
String letterCreatureAskClip(LetterCreatureStep s) => 'lc_${s.part.name}_${s.letter.toLowerCase()}';

/// The right part, sound and word together: "Rrr, rrr, round!"
String letterCreatureYesClip(CreaturePart part, int option) => 'lc_yes_${part.name}_$option';

/// "Three."
String numberClip(int n) => 'num_$n';

/// "One, two, three."
String countClip(int n) => 'count_$n';

/// "Purple!"
String colorClip(String color) => 'color_${voiceSlug(color)}';

/// "Can you find... the number seven?"
String findNumberClip(int n) => 'find_num_$n';

/// "It's a star!": the picture the dots made.
String dotsDoneClip(DotPicture p) => 'dots_${p.id}';

// The first games' voices (2026-10-13): the launch set and the first
// expansion batch were built before the Toybox could speak, so a
// pre-reader got pictures and silence. These are their prompts, names and
// praise.

/// "Three flowers!": Counting Garden's answer, said back.
String countingYesClip(int n) => 'counting_yes_$n';

/// "I only eat red food!": the monster's sign, said.
String monsterRuleClip(MonsterRule r) => 'monster_${voiceSlug(r.words)}';

/// Why the odd one out is odd (color, shape, kind or use).
String oddYesClip(String rule) => 'odd_yes_$rule';

/// [kStories] at [story], told as it plays back.
String storyTellingClip(int story) => 'stories_$story';

/// "Caterpillar!": a story's picture, named as its card goes in.
String storyCardClip(String emoji) {
  final word = kStoryWords[emoji];
  if (word == null) return wordForEmoji(emoji)!.clip;
  return kWordsByName[word]?.clip ?? 'card_${voiceSlug(word)}';
}

/// The animal's name: its picture word's clip where there is one.
String farmNameClip(FarmAnimal a) => kWordsByName[a.id]?.clip ?? 'farm_${a.id}';

/// "That's Daddy!": who a face is, from the clip that asks for them (a
/// [WhoFace.ask]). The child herself has none.
String whoThatsClip(String ask) => ask.replaceFirst('who_', 'who_thats_');

/// "Yes! The cow says moo!"
String farmYesClip(FarmAnimal a) => 'farm_yes_${a.id}';

/// "Where's the cow?"
String farmAskClip(FarmAnimal a) => 'farm_ask_${a.id}';

/// "Circle!"
String shapeNameClip(ToyShape s) => 'shape_${s.name}';

/// "Pop the blue bubbles!"
String bubblesCallClip(String color) => 'bubbles_$color';

/// The crayons and paints by name, as the coloring games say them.
const Map<String, String> kCrayonWords = {
  'red': 'red', 'orange': 'orange', 'yellow': 'yellow', 'lime': 'light green', 'green': 'green', 'sky': 'light blue', //
  'blue': 'blue', 'purple': 'purple', 'pink': 'pink', 'brown': 'brown', 'gray': 'gray', 'white': 'white', 'black': 'black',
};

// Color Mixer (2026-12-22). A color's name alone is [colorClip].

/// "Red and yellow make... orange!"
String mixMakesClip(MixColor c) => 'mixer_makes_${c.name}';

/// "Can you make... orange?"
String mixAskClip(MixColor c) => 'mixer_ask_${c.name}';

/// "What do red and yellow make?"
String mixGuessClip(MixColor c) => 'mixer_guess_${c.name}';

/// The word clip for a picture shown as [emoji], or null.
String? emojiWordClip(String emoji) => wordForEmoji(emoji)?.clip;

// The fourth set (2026-10-13): Dice Dash, Block Tower, Drum Count and
// Peekaboo Pals.

/// "Four! Hop four times!"
String diceHopClip(int n) => 'dice_hop_$n';

/// "Six! Where will you land?"
String diceLandClip(int n) => 'dice_land_$n';

/// "Three and two make five! Hop five times!"
String diceTwoClip(int a, int b) => 'dice_two_${a}_$b';

/// "Build a tower five blocks tall!"
String towerBuildClip(int n) => 'tower_build_$n';

/// "Five blocks tall! Up you go!"
String towerYesClip(int n) => 'tower_yes_$n';

/// "Play four beats on the drum!"
String drumPlayClip(int n) => 'drum_play_$n';

/// "Four beats!"
String drumYesClip(int n) => 'drum_yes_$n';

/// "That was six beats." (what she played)
String drumWasClip(int n) => 'drum_was_$n';

/// "Five friends are playing!"
String peekPlayClip(int n) => 'peek_play_$n';

/// "There are five friends. How many are hiding?"
String peekSignClip(int n) => 'peek_sign_$n';

/// "Three were hiding!"
String peekYesClip(int n) => 'peek_yes_$n';

/// Lines that aren't about one letter or word.
abstract final class VoiceLine {
  static const diceRoll = 'dice_roll';
  static const diceAgain = 'dice_again';
  static const diceLadder = 'dice_ladder';
  static const diceSlide = 'dice_slide';
  static const diceCake = 'dice_cake';
  static const towerMatch = 'tower_match';
  static const towerMore = 'tower_more';
  static const towerLess = 'tower_less';
  static const towerShort = 'tower_short';
  static const towerTall = 'tower_tall';
  static const towerCrash = 'tower_crash';
  static const drumAlong = 'drum_along';
  static const drumWatch = 'drum_watch';
  static const drumHidden = 'drum_hidden';
  static const drumAsk = 'drum_ask';
  static const peekHide = 'peek_hide';
  static const peekAsk = 'peek_ask';
  static const peekBoo = 'peek_boo';
  static const countingStart = 'counting_start';
  static const countingAsk = 'counting_ask';
  static const monsterYum = 'monster_yum';
  static const monsterNo = 'monster_no';
  static const monsterFull = 'monster_full';
  static const oddAsk = 'odd_ask';
  static const patternsGap = 'patterns_gap';
  static const patternsTower = 'patterns_tower';
  static const patternsYes = 'patterns_yes';
  static const shadowsAsk = 'shadows_ask';
  static const sizesAsk = 'sizes_ask';
  static const sizesDone = 'sizes_done';
  static const sizesBiggest = 'sizes_biggest';
  static const sizesBiggestDone = 'sizes_biggest_done';
  static const sudokuAsk = 'sudoku_ask';
  static const sudokuRule = 'sudoku_rule';
  static const sudokuDone = 'sudoku_done';

  /// The two above for pictures that aren't fruit.
  static const sudokuAskAny = 'sudoku_ask_any';
  static const sudokuRuleAny = 'sudoku_rule_any';
  static const storiesFirst = 'stories_first';
  static const diffAsk = 'diff_ask';
  static const mazeAsk = 'maze_ask';
  static const mazeDone = 'maze_done';
  static const coloringAsk = 'coloring_ask';
  static const coloringDone = 'coloring_done';
  static const jigsawAsk = 'jigsaw_ask';
  static const jigsawDone = 'jigsaw_done';
  static const paintStart = 'paint_start';
  static const farmWho = 'farm_who';
  static const memoryAsk = 'memory_ask';
  static const memoryMatch = 'memory_match';
  static const shapesAsk = 'shapes_ask';
  static const bubblesStart = 'bubbles_start';
  static const musicStart = 'music_start';
  static const musicLights = 'music_lights';
  static const musicEcho = 'music_echo';
  static const musicTurn = 'music_turn';
  static const musicYes = 'music_yes';
  /// The Toybox itself, over whatever game is open (game_host.dart).
  static const twoMinutes = 'toybox_two_minutes';
  static const sleeping = 'toybox_sleeping';
  static const lettersHear = 'letters_hear';
  static const traceLines = 'trace_lines';
  static const traceName = 'trace_name';
  static const traceNameDone = 'trace_name_done';
  static const breatheTap = 'breathe_tap';
  static const breatheStart = 'breathe_start';
  static const breatheIn = 'breathe_in';
  static const breatheOut = 'breathe_out';
  static const breatheDone = 'breathe_done';
  static const makeCreature = 'make_creature';
  static const dotsNumbers = 'dots_numbers';
  static const dotsLetters = 'dots_letters';
  static const bigLittleStart = 'biglittle_start';
  static const bigLittleDone = 'biglittle_done';
  static const balanceAsk = 'balance_ask';
  static const balanceFewer = 'balance_ask_fewer';
  static const balanceBuild = 'balance_build';
  static const balanceEven = 'balance_even';
  static const spellMissing = 'spell_missing';
  static const spellBuild = 'spell_build';
  static const tallyStart = 'tally_start';
  static const tallyFive = 'tally_five';
  static const tallyTap = 'tally_tap';
  static const tallyAsk = 'tally_ask';
  static const hundredHiding = 'hundred_hiding';
  static const freezeStart = 'freeze_start';
  static const freezeStop = 'freeze_stop';
  static const freezeGo = 'freeze_go';
  static const freezeDone = 'freeze_done';
  static const seqStart = 'seq_start';
  static const dressDone = 'dress_done';
  static const storyPick = 'story_pick';
  static const storyEnd = 'story_end';
  static const whoYes = 'who_yes';
  static const whoYesYou = 'who_yes_you';
  static const cookiesBell = 'cookies_bell';
  static const ccountDance = 'ccount_dance';
  static const snackLook = 'snack_look';
  static const fingersMore = 'fingers_more';
  static const fingersFewer = 'fingers_fewer';
  static const fingersFive = 'fingers_five';
  static const fingersWhich = 'fingers_which';
  static const fingersHighFive = 'fingers_highfive';
  static const raceGo = 'race_go';
  static const beadsMore = 'beads_more';
  static const beadsFewer = 'beads_fewer';
  static const beadsWhich = 'beads_which';
  static const shareAsk = 'share_ask';
  static const shareFewer = 'share_fewer';
  static const shareMore = 'share_more';
  static const shareLeft = 'share_left';
  static const busStopAsk = 'busstop_ask';
  static const rocketBlastOff = 'rocket_blastoff';
  static const trainNext = 'train_next';
  static const trainMissing = 'train_missing';
  static const trainGo = 'train_go';
  static const castleStart = 'castle_start';
  static const castleDone = 'castle_done';
  static const caterpillarStart = 'caterpillar_start';
  static const caterpillarNext = 'caterpillar_next';
  static const caterpillarMissing = 'caterpillar_missing';
  static const caterpillarTens = 'caterpillar_tens';
  static const caterpillarDone = 'caterpillar_done';
  static const mixerStart = 'mixer_start';
  static const mixerDone = 'mixer_done';
}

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
