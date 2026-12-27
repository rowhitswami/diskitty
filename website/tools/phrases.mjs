/** Japanese and Chinese have no spaces, so browsers break large headings in the middle of a word. This marks where a break is fine: in Japanese after a word in hiragana and before one that isn't, in Chinese between any two words. */
export function phrases(text, code) {
  let marked = '', last = '';
  for (const { segment } of new Intl.Segmenter(code, { granularity: 'word' }).segment(text)) {
    const isWord = /^[^\p{P}\s]/u.test(segment);
    if (code === 'ja' ? last.endsWith('、') || (isWord && /\p{sc=Hiragana}$/u.test(last) && !/^\p{sc=Hiragana}/u.test(segment)) : isWord && /[^\p{P}\s]$/u.test(last)) marked += '<wbr>';
    marked += segment;
    last = segment;
  }
  // Words that the browser's dictionary takes apart, and small words that shouldn't stand at the start or the end of a line.
  return code === 'ja' ? marked.replace(/(取り|空き|使い|巻き|繰り)<wbr>(?=容量|終え|戻|返)/g, '$1') : marked.replace(/<wbr>(?=[的了吗呢着过得上体器存建口包源办]|看好|回来)|(?<=[不没很太最更每旧大])<wbr>/g, '');
}
