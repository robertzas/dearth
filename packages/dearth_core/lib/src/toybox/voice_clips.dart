import 'dart:math';

import 'balance.dart';
import 'compare.dart';
import 'creature.dart';
import 'creaturecount.dart';
import 'dots.dart';
import 'dressup.dart';
import 'expansion.dart';
import 'fishing.dart';
import 'freeze.dart';
import 'hop.dart';
import 'ispy.dart';
import 'lettercreature.dart';
import 'lettermonster.dart';
import 'mixer.dart';
import 'rounds.dart';
import 'sight.dart';
import 'voice_lengths.g.dart';
import 'voice_line.dart';
import 'whosthat.dart';
import 'words.dart';
import 'zoo.dart';

// The clip ids the games ask for, one function a kind of line. The words of each
// are in voice.dart (kVoiceLines), where the format is explained.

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
