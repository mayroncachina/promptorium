// SPEC-124 R2 · When the app suggests the judge.
//
// The app suggests the judge only when the choice is not obvious; the
// button stays available either way (R1). The Prompt's rule is here; the
// Quadro's (gates and diff sizes) sits beside it.

/// Each answer must pass this many words for the Prompt to suggest the
/// judge (R2).
const judgeSuggestMinWords = 400;

/// The strip of the Prompt's suggestion (R2).
const judgeSuggestPromptText =
    'Respostas longas e parecidas: o juiz pode ajudar.';

/// What the app says about calling the judge (R2).
enum JudgeHint {
  /// The choice is not obvious: the strip suggests the judge.
  suggested,

  /// Nothing to suggest; the button is still there.
  none,
}

/// Words of [text] (runs of non-space characters).
int judgeWordCount(String text) => RegExp(r'\S+').allMatches(text).length;

/// The Prompt's rule (R2): both answers ready and each over
/// [judgeSuggestMinWords] words.
JudgeHint promptJudgeHint({
  required bool bothReady,
  required int wordsA,
  required int wordsB,
}) =>
    bothReady && wordsA > judgeSuggestMinWords && wordsB > judgeSuggestMinWords
    ? JudgeHint.suggested
    : JudgeHint.none;
