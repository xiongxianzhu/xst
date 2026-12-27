export type Locale = 'zh-CN' | 'en';

// Both routes are standalone HTML. Keep the other translation next to each
// changing string so switching languages never has to reload the document.
export function translations(lang: Locale) {
  return (zh: string, en: string) => ({
    zh, en,
    text: lang === 'en' ? en : zh,
    other: lang === 'en' ? zh : en,
  });
}

export type Phrase = ReturnType<ReturnType<typeof translations>>;

export function label(value: Phrase) {
  return { 'aria-label': value.text, 'data-other-label': value.other };
}
