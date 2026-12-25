/// UI string keys and the English / Punjabi (Gurmukhi) / Hindi
/// (Devanagari) catalogs.
///
/// Every key must exist in every locale with a non-empty value; the
/// completeness test in `test/run_tests.dart` enforces that, and
/// [StringCatalog] (see `catalog.dart`) provides the same check at
/// runtime for CI or a debug screen.
///
/// Editor loanwords that are standard in Punjabi/Hindi software UI
/// (ਟਾਈਮਲਾਈਨ / टाइमलाइन, ਐਕਸਪੋਰਟ / एक्सपोर्ट, ਫਿਲਟਰ / फ़िल्टर) are kept
/// as loanwords in the local script rather than forced translations, so
/// the labels match what editors already recognise. Wording still needs
/// a native-speaker review pass before release; see
/// `docs/ACCESSIBILITY.md` and the package README.
///
/// Placeholders use `{name}` syntax and are substituted by
/// `Strings.tr`; placeholder names must match across locales (tested).
library;

import 'locale.dart';

/// A UI string key. [id] is the stable wire/debug name; never rename an
/// id once shipped, add a new key instead.
enum L10nKey {
  /// "Home" / "ਘਰ" / "घर".
  home('home'),

  /// "Projects" / "ਪ੍ਰੋਜੈਕਟ" / "परियोजनाएँ".
  projects('projects'),

  /// "Templates" / "ਟੈਂਪਲੇਟ" / "टेम्पलेट".
  templates('templates'),

  /// "New project" / "ਨਵਾਂ ਪ੍ਰੋਜੈਕਟ" / "नया प्रोजेक्ट".
  newProject('newProject'),

  /// "Open project" / "ਪ੍ਰੋਜੈਕਟ ਖੋਲ੍ਹੋ" / "प्रोजेक्ट खोलें".
  openProject('openProject'),

  /// "Recent projects" / "ਹਾਲੀਆ ਪ੍ਰੋਜੈਕਟ" / "हाल के प्रोजेक्ट".
  recentProjects('recentProjects'),

  /// "Search projects" / "ਪ੍ਰੋਜੈਕਟ ਖੋਜੋ" / "प्रोजेक्ट खोजें".
  searchProjects('searchProjects'),

  /// "No projects yet" / "ਅਜੇ ਕੋਈ ਪ੍ਰੋਜੈਕਟ ਨਹੀਂ" / "अभी कोई प्रोजेक्ट नहीं".
  noProjectsYet('noProjectsYet'),

  /// "Create your first project" / "ਆਪਣਾ ਪਹਿਲਾ ਪ੍ਰੋਜੈਕਟ ਬਣਾਓ" / "अपना पहला प्रोजेक्ट बनाएँ".
  createFirstProject('createFirstProject'),

  /// "Import media" / "ਮੀਡੀਆ ਆਯਾਤ ਕਰੋ" / "मीडिया आयात करें".
  importMedia('importMedia'),

  /// "Editor" / "ਐਡੀਟਰ" / "एडिटर".
  editor('editor'),

  /// "Timeline" / "ਟਾਈਮਲਾਈਨ" / "टाइमलाइन".
  timeline('timeline'),

  /// "Preview" / "ਪੂਰਵ-ਝਲਕ" / "पूर्वावलोकन".
  preview('preview'),

  /// "Play" / "ਚਲਾਓ" / "चलाएँ".
  play('play'),

  /// "Pause" / "ਰੋਕੋ" / "रोकें".
  pause('pause'),

  /// "Split" / "ਵੰਡੋ" / "विभाजित करें".
  split('split'),

  /// "Trim" / "ਟ੍ਰਿਮ ਕਰੋ" / "ट्रिम करें".
  trim('trim'),

  /// "Speed" / "ਰਫ਼ਤਾਰ" / "गति".
  speed('speed'),

  /// "Reverse" / "ਉਲਟਾ ਕਰੋ" / "उल्टा करें".
  reverse('reverse'),

  /// "Freeze frame" / "ਫ੍ਰੀਜ਼ ਫ੍ਰੇਮ" / "फ़्रीज़ फ़्रेम".
  freezeFrame('freezeFrame'),

  /// "Crop" / "ਕ੍ਰੌਪ ਕਰੋ" / "क्रॉप करें".
  crop('crop'),

  /// "Rotate" / "ਘੁੰਮਾਓ" / "घुमाएँ".
  rotate('rotate'),

  /// "Flip" / "ਪਲਟੋ" / "पलटें".
  flip('flip'),

  /// "Adjust" / "ਐਡਜਸਟ ਕਰੋ" / "समायोजित करें".
  adjust('adjust'),

  /// "Filters" / "ਫਿਲਟਰ" / "फ़िल्टर".
  filters('filters'),

  /// "Effects" / "ਇਫੈਕਟਸ" / "इफ़ेक्ट".
  effects('effects'),

  /// "Transitions" / "ਟ੍ਰਾਂਜ਼ੀਸ਼ਨ" / "ट्रांज़िशन".
  transitions('transitions'),

  /// "Overlay" / "ਓਵਰਲੇ" / "ओवरले".
  overlay('overlay'),

  /// "Stickers" / "ਸਟਿੱਕਰ" / "स्टिकर".
  stickers('stickers'),

  /// "Background" / "ਪਿਛੋਕੜ" / "पृष्ठभूमि".
  background('background'),

  /// "Canvas" / "ਕੈਨਵਸ" / "कैनवास".
  canvas('canvas'),

  /// "Aspect ratio" / "ਪਹਿਲੂ ਅਨੁਪਾਤ" / "पक्ष अनुपात".
  aspectRatio('aspectRatio'),

  /// "Text" / "ਟੈਕਸਟ" / "टेक्स्ट".
  text('text'),

  /// "Add text" / "ਟੈਕਸਟ ਜੋੜੋ" / "टेक्स्ट जोड़ें".
  addText('addText'),

  /// "Captions" / "ਕੈਪਸ਼ਨ" / "कैप्शन".
  captions('captions'),

  /// "Add captions" / "ਕੈਪਸ਼ਨ ਜੋੜੋ" / "कैप्शन जोड़ें".
  addCaptions('addCaptions'),

  /// "Font" / "ਫੌਂਟ" / "फ़ॉन्ट".
  font('font'),

  /// "Text style" / "ਟੈਕਸਟ ਸ਼ੈਲੀ" / "टेक्स्ट शैली".
  textStyle('textStyle'),

  /// "Audio" / "ਆਡੀਓ" / "ऑडियो".
  audio('audio'),

  /// "Add audio" / "ਆਡੀਓ ਜੋੜੋ" / "ऑडियो जोड़ें".
  addAudio('addAudio'),

  /// "Music" / "ਸੰਗੀਤ" / "संगीत".
  music('music'),

  /// "Voiceover" / "ਵੌਇਸਓਵਰ" / "वॉयसओवर".
  voiceover('voiceover'),

  /// "Volume" / "ਆਵਾਜ਼ ਦਾ ਪੱਧਰ" / "आवाज़ का स्तर".
  volume('volume'),

  /// "Mute" / "ਮਿਊਟ ਕਰੋ" / "म्यूट करें".
  mute('mute'),

  /// "Fade in" / "ਫੇਡ ਇਨ" / "फ़ेड इन".
  fadeIn('fadeIn'),

  /// "Fade out" / "ਫੇਡ ਆਊਟ" / "फ़ेड आउट".
  fadeOut('fadeOut'),

  /// "Extract audio" / "ਆਡੀਓ ਕੱਢੋ" / "ऑडियो निकालें".
  extractAudio('extractAudio'),

  /// "Beauty" / "ਬਿਊਟੀ" / "ब्यूटी".
  beauty('beauty'),

  /// "Retouch" / "ਰੀਟਚ" / "रीटच".
  retouch('retouch'),

  /// "Makeup" / "ਮੇਕਅੱਪ" / "मेकअप".
  makeup('makeup'),

  /// "Export" / "ਐਕਸਪੋਰਟ ਕਰੋ" / "एक्सपोर्ट करें".
  export('export'),

  /// "Export video" / "ਵੀਡੀਓ ਐਕਸਪੋਰਟ ਕਰੋ" / "वीडियो एक्सपोर्ट करें".
  exportVideo('exportVideo'),

  /// "Resolution" / "ਰੈਜ਼ੋਲਿਊਸ਼ਨ" / "रिज़ॉल्यूशन".
  resolution('resolution'),

  /// "Frame rate" / "ਫ੍ਰੇਮ ਰੇਟ" / "फ़्रेम दर".
  frameRate('frameRate'),

  /// "Quality" / "ਕੁਆਲਿਟੀ" / "गुणवत्ता".
  quality('quality'),

  /// "Exporting…" / "ਐਕਸਪੋਰਟ ਹੋ ਰਿਹਾ ਹੈ…" / "एक्सपोर्ट हो रहा है…".
  exporting('exporting'),

  /// "Export complete" / "ਐਕਸਪੋਰਟ ਪੂਰਾ ਹੋ ਗਿਆ" / "एक्सपोर्ट पूरा हो गया".
  exportComplete('exportComplete'),

  /// "Share" / "ਸਾਂਝਾ ਕਰੋ" / "साझा करें".
  share('share'),

  /// "Settings" / "ਸੈਟਿੰਗਾਂ" / "सेटिंग".
  settings('settings'),

  /// "Language" / "ਭਾਸ਼ਾ" / "भाषा".
  language('language'),

  /// "Accessibility" / "ਪਹੁੰਚਯੋਗਤਾ" / "सुगम्यता".
  accessibility('accessibility'),

  /// "Large text" / "ਵੱਡਾ ਟੈਕਸਟ" / "बड़ा टेक्स्ट".
  largeText('largeText'),

  /// "Reduce motion" / "ਗਤੀ ਘਟਾਓ" / "गति कम करें".
  reduceMotion('reduceMotion'),

  /// "Save" / "ਸੰਭਾਲੋ" / "सहेजें".
  save('save'),

  /// "Cancel" / "ਰੱਦ ਕਰੋ" / "रद्द करें".
  cancel('cancel'),

  /// "Delete" / "ਮਿਟਾਓ" / "हटाएँ".
  delete('delete'),

  /// "Duplicate" / "ਨਕਲ ਬਣਾਓ" / "प्रतिलिपि बनाएँ".
  duplicate('duplicate'),

  /// "Rename" / "ਨਾਂ ਬਦਲੋ" / "नाम बदलें".
  rename('rename'),

  /// "Undo" / "ਵਾਪਸ ਕਰੋ" / "पूर्ववत करें".
  undo('undo'),

  /// "Redo" / "ਫਿਰ ਕਰੋ" / "फिर से करें".
  redo('redo'),

  /// "Done" / "ਹੋ ਗਿਆ" / "हो गया".
  done('done'),

  /// "Back" / "ਵਾਪਸ" / "वापस".
  back('back'),

  /// "Close" / "ਬੰਦ ਕਰੋ" / "बंद करें".
  close('close'),

  /// "Help" / "ਮਦਦ" / "सहायता".
  help('help'),

  /// "Loading…" / "ਲੋਡ ਹੋ ਰਿਹਾ ਹੈ…" / "लोड हो रहा है…".
  loading('loading'),

  /// "Retry" / "ਫਿਰ ਕੋਸ਼ਿਸ਼ ਕਰੋ" / "फिर कोशिश करें".
  retry('retry'),

  /// "Delete '{name}'?" / "ਕੀ '{name}' ਮਿਟਾਉਣਾ ਹੈ?" / "क्या '{name}' हटाएँ?".
  deleteProjectConfirm('deleteProjectConfirm'),

  /// "{count} clips selected" / "{count} ਕਲਿੱਪ ਚੁਣੀਆਂ ਗਈਆਂ" / "{count} क्लिप चुनी गईं".
  clipsSelected('clipsSelected'),

  /// "Exporting {percent}%" / "{percent}% ਐਕਸਪੋਰਟ ਹੋ ਰਿਹਾ ਹੈ" / "{percent}% एक्सपोर्ट हो रहा है".
  exportingPercent('exportingPercent'),

  /// "Unsaved changes" / "ਨਾ-ਸੰਭਾਲੇ ਬਦਲਾਅ" / "बिना सहेजे बदलाव".
  unsavedChanges('unsavedChanges'),

  /// "Discard" / "ਛੱਡ ਦਿਓ" / "छोड़ दें".
  discard('discard'),

  /// "Keep editing" / "ਸੰਪਾਦਨ ਜਾਰੀ ਰੱਖੋ" / "संपादन जारी रखें".
  keepEditing('keepEditing'),
  ;

  const L10nKey(this.id);

  /// Stable identifier, e.g. `newProject`.
  final String id;

  /// Looks a key up by [id], or returns `null` for an unknown id.
  static L10nKey? fromId(String id) {
    for (final key in L10nKey.values) {
      if (key.id == id) return key;
    }
    return null;
  }
}

/// English strings.
const Map<L10nKey, String> enStrings = <L10nKey, String>{
  L10nKey.home: 'Home',
  L10nKey.projects: 'Projects',
  L10nKey.templates: 'Templates',
  L10nKey.newProject: 'New project',
  L10nKey.openProject: 'Open project',
  L10nKey.recentProjects: 'Recent projects',
  L10nKey.searchProjects: 'Search projects',
  L10nKey.noProjectsYet: 'No projects yet',
  L10nKey.createFirstProject: 'Create your first project',
  L10nKey.importMedia: 'Import media',
  L10nKey.editor: 'Editor',
  L10nKey.timeline: 'Timeline',
  L10nKey.preview: 'Preview',
  L10nKey.play: 'Play',
  L10nKey.pause: 'Pause',
  L10nKey.split: 'Split',
  L10nKey.trim: 'Trim',
  L10nKey.speed: 'Speed',
  L10nKey.reverse: 'Reverse',
  L10nKey.freezeFrame: 'Freeze frame',
  L10nKey.crop: 'Crop',
  L10nKey.rotate: 'Rotate',
  L10nKey.flip: 'Flip',
  L10nKey.adjust: 'Adjust',
  L10nKey.filters: 'Filters',
  L10nKey.effects: 'Effects',
  L10nKey.transitions: 'Transitions',
  L10nKey.overlay: 'Overlay',
  L10nKey.stickers: 'Stickers',
  L10nKey.background: 'Background',
  L10nKey.canvas: 'Canvas',
  L10nKey.aspectRatio: 'Aspect ratio',
  L10nKey.text: 'Text',
  L10nKey.addText: 'Add text',
  L10nKey.captions: 'Captions',
  L10nKey.addCaptions: 'Add captions',
  L10nKey.font: 'Font',
  L10nKey.textStyle: 'Text style',
  L10nKey.audio: 'Audio',
  L10nKey.addAudio: 'Add audio',
  L10nKey.music: 'Music',
  L10nKey.voiceover: 'Voiceover',
  L10nKey.volume: 'Volume',
  L10nKey.mute: 'Mute',
  L10nKey.fadeIn: 'Fade in',
  L10nKey.fadeOut: 'Fade out',
  L10nKey.extractAudio: 'Extract audio',
  L10nKey.beauty: 'Beauty',
  L10nKey.retouch: 'Retouch',
  L10nKey.makeup: 'Makeup',
  L10nKey.export: 'Export',
  L10nKey.exportVideo: 'Export video',
  L10nKey.resolution: 'Resolution',
  L10nKey.frameRate: 'Frame rate',
  L10nKey.quality: 'Quality',
  L10nKey.exporting: 'Exporting…',
  L10nKey.exportComplete: 'Export complete',
  L10nKey.share: 'Share',
  L10nKey.settings: 'Settings',
  L10nKey.language: 'Language',
  L10nKey.accessibility: 'Accessibility',
  L10nKey.largeText: 'Large text',
  L10nKey.reduceMotion: 'Reduce motion',
  L10nKey.save: 'Save',
  L10nKey.cancel: 'Cancel',
  L10nKey.delete: 'Delete',
  L10nKey.duplicate: 'Duplicate',
  L10nKey.rename: 'Rename',
  L10nKey.undo: 'Undo',
  L10nKey.redo: 'Redo',
  L10nKey.done: 'Done',
  L10nKey.back: 'Back',
  L10nKey.close: 'Close',
  L10nKey.help: 'Help',
  L10nKey.loading: 'Loading…',
  L10nKey.retry: 'Retry',
  L10nKey.deleteProjectConfirm: 'Delete \'{name}\'?',
  L10nKey.clipsSelected: '{count} clips selected',
  L10nKey.exportingPercent: 'Exporting {percent}%',
  L10nKey.unsavedChanges: 'Unsaved changes',
  L10nKey.discard: 'Discard',
  L10nKey.keepEditing: 'Keep editing',
};

/// Punjabi (Gurmukhi) strings.
const Map<L10nKey, String> paStrings = <L10nKey, String>{
  L10nKey.home: 'ਘਰ',
  L10nKey.projects: 'ਪ੍ਰੋਜੈਕਟ',
  L10nKey.templates: 'ਟੈਂਪਲੇਟ',
  L10nKey.newProject: 'ਨਵਾਂ ਪ੍ਰੋਜੈਕਟ',
  L10nKey.openProject: 'ਪ੍ਰੋਜੈਕਟ ਖੋਲ੍ਹੋ',
  L10nKey.recentProjects: 'ਹਾਲੀਆ ਪ੍ਰੋਜੈਕਟ',
  L10nKey.searchProjects: 'ਪ੍ਰੋਜੈਕਟ ਖੋਜੋ',
  L10nKey.noProjectsYet: 'ਅਜੇ ਕੋਈ ਪ੍ਰੋਜੈਕਟ ਨਹੀਂ',
  L10nKey.createFirstProject: 'ਆਪਣਾ ਪਹਿਲਾ ਪ੍ਰੋਜੈਕਟ ਬਣਾਓ',
  L10nKey.importMedia: 'ਮੀਡੀਆ ਆਯਾਤ ਕਰੋ',
  L10nKey.editor: 'ਐਡੀਟਰ',
  L10nKey.timeline: 'ਟਾਈਮਲਾਈਨ',
  L10nKey.preview: 'ਪੂਰਵ-ਝਲਕ',
  L10nKey.play: 'ਚਲਾਓ',
  L10nKey.pause: 'ਰੋਕੋ',
  L10nKey.split: 'ਵੰਡੋ',
  L10nKey.trim: 'ਟ੍ਰਿਮ ਕਰੋ',
  L10nKey.speed: 'ਰਫ਼ਤਾਰ',
  L10nKey.reverse: 'ਉਲਟਾ ਕਰੋ',
  L10nKey.freezeFrame: 'ਫ੍ਰੀਜ਼ ਫ੍ਰੇਮ',
  L10nKey.crop: 'ਕ੍ਰੌਪ ਕਰੋ',
  L10nKey.rotate: 'ਘੁੰਮਾਓ',
  L10nKey.flip: 'ਪਲਟੋ',
  L10nKey.adjust: 'ਐਡਜਸਟ ਕਰੋ',
  L10nKey.filters: 'ਫਿਲਟਰ',
  L10nKey.effects: 'ਇਫੈਕਟਸ',
  L10nKey.transitions: 'ਟ੍ਰਾਂਜ਼ੀਸ਼ਨ',
  L10nKey.overlay: 'ਓਵਰਲੇ',
  L10nKey.stickers: 'ਸਟਿੱਕਰ',
  L10nKey.background: 'ਪਿਛੋਕੜ',
  L10nKey.canvas: 'ਕੈਨਵਸ',
  L10nKey.aspectRatio: 'ਪਹਿਲੂ ਅਨੁਪਾਤ',
  L10nKey.text: 'ਟੈਕਸਟ',
  L10nKey.addText: 'ਟੈਕਸਟ ਜੋੜੋ',
  L10nKey.captions: 'ਕੈਪਸ਼ਨ',
  L10nKey.addCaptions: 'ਕੈਪਸ਼ਨ ਜੋੜੋ',
  L10nKey.font: 'ਫੌਂਟ',
  L10nKey.textStyle: 'ਟੈਕਸਟ ਸ਼ੈਲੀ',
  L10nKey.audio: 'ਆਡੀਓ',
  L10nKey.addAudio: 'ਆਡੀਓ ਜੋੜੋ',
  L10nKey.music: 'ਸੰਗੀਤ',
  L10nKey.voiceover: 'ਵੌਇਸਓਵਰ',
  L10nKey.volume: 'ਆਵਾਜ਼ ਦਾ ਪੱਧਰ',
  L10nKey.mute: 'ਮਿਊਟ ਕਰੋ',
  L10nKey.fadeIn: 'ਫੇਡ ਇਨ',
  L10nKey.fadeOut: 'ਫੇਡ ਆਊਟ',
  L10nKey.extractAudio: 'ਆਡੀਓ ਕੱਢੋ',
  L10nKey.beauty: 'ਬਿਊਟੀ',
  L10nKey.retouch: 'ਰੀਟਚ',
  L10nKey.makeup: 'ਮੇਕਅੱਪ',
  L10nKey.export: 'ਐਕਸਪੋਰਟ ਕਰੋ',
  L10nKey.exportVideo: 'ਵੀਡੀਓ ਐਕਸਪੋਰਟ ਕਰੋ',
  L10nKey.resolution: 'ਰੈਜ਼ੋਲਿਊਸ਼ਨ',
  L10nKey.frameRate: 'ਫ੍ਰੇਮ ਰੇਟ',
  L10nKey.quality: 'ਕੁਆਲਿਟੀ',
  L10nKey.exporting: 'ਐਕਸਪੋਰਟ ਹੋ ਰਿਹਾ ਹੈ…',
  L10nKey.exportComplete: 'ਐਕਸਪੋਰਟ ਪੂਰਾ ਹੋ ਗਿਆ',
  L10nKey.share: 'ਸਾਂਝਾ ਕਰੋ',
  L10nKey.settings: 'ਸੈਟਿੰਗਾਂ',
  L10nKey.language: 'ਭਾਸ਼ਾ',
  L10nKey.accessibility: 'ਪਹੁੰਚਯੋਗਤਾ',
  L10nKey.largeText: 'ਵੱਡਾ ਟੈਕਸਟ',
  L10nKey.reduceMotion: 'ਗਤੀ ਘਟਾਓ',
  L10nKey.save: 'ਸੰਭਾਲੋ',
  L10nKey.cancel: 'ਰੱਦ ਕਰੋ',
  L10nKey.delete: 'ਮਿਟਾਓ',
  L10nKey.duplicate: 'ਨਕਲ ਬਣਾਓ',
  L10nKey.rename: 'ਨਾਂ ਬਦਲੋ',
  L10nKey.undo: 'ਵਾਪਸ ਕਰੋ',
  L10nKey.redo: 'ਫਿਰ ਕਰੋ',
  L10nKey.done: 'ਹੋ ਗਿਆ',
  L10nKey.back: 'ਵਾਪਸ',
  L10nKey.close: 'ਬੰਦ ਕਰੋ',
  L10nKey.help: 'ਮਦਦ',
  L10nKey.loading: 'ਲੋਡ ਹੋ ਰਿਹਾ ਹੈ…',
  L10nKey.retry: 'ਫਿਰ ਕੋਸ਼ਿਸ਼ ਕਰੋ',
  L10nKey.deleteProjectConfirm: 'ਕੀ \'{name}\' ਮਿਟਾਉਣਾ ਹੈ?',
  L10nKey.clipsSelected: '{count} ਕਲਿੱਪ ਚੁਣੀਆਂ ਗਈਆਂ',
  L10nKey.exportingPercent: '{percent}% ਐਕਸਪੋਰਟ ਹੋ ਰਿਹਾ ਹੈ',
  L10nKey.unsavedChanges: 'ਨਾ-ਸੰਭਾਲੇ ਬਦਲਾਅ',
  L10nKey.discard: 'ਛੱਡ ਦਿਓ',
  L10nKey.keepEditing: 'ਸੰਪਾਦਨ ਜਾਰੀ ਰੱਖੋ',
};

/// Hindi (Devanagari) strings.
const Map<L10nKey, String> hiStrings = <L10nKey, String>{
  L10nKey.home: 'घर',
  L10nKey.projects: 'परियोजनाएँ',
  L10nKey.templates: 'टेम्पलेट',
  L10nKey.newProject: 'नया प्रोजेक्ट',
  L10nKey.openProject: 'प्रोजेक्ट खोलें',
  L10nKey.recentProjects: 'हाल के प्रोजेक्ट',
  L10nKey.searchProjects: 'प्रोजेक्ट खोजें',
  L10nKey.noProjectsYet: 'अभी कोई प्रोजेक्ट नहीं',
  L10nKey.createFirstProject: 'अपना पहला प्रोजेक्ट बनाएँ',
  L10nKey.importMedia: 'मीडिया आयात करें',
  L10nKey.editor: 'एडिटर',
  L10nKey.timeline: 'टाइमलाइन',
  L10nKey.preview: 'पूर्वावलोकन',
  L10nKey.play: 'चलाएँ',
  L10nKey.pause: 'रोकें',
  L10nKey.split: 'विभाजित करें',
  L10nKey.trim: 'ट्रिम करें',
  L10nKey.speed: 'गति',
  L10nKey.reverse: 'उल्टा करें',
  L10nKey.freezeFrame: 'फ़्रीज़ फ़्रेम',
  L10nKey.crop: 'क्रॉप करें',
  L10nKey.rotate: 'घुमाएँ',
  L10nKey.flip: 'पलटें',
  L10nKey.adjust: 'समायोजित करें',
  L10nKey.filters: 'फ़िल्टर',
  L10nKey.effects: 'इफ़ेक्ट',
  L10nKey.transitions: 'ट्रांज़िशन',
  L10nKey.overlay: 'ओवरले',
  L10nKey.stickers: 'स्टिकर',
  L10nKey.background: 'पृष्ठभूमि',
  L10nKey.canvas: 'कैनवास',
  L10nKey.aspectRatio: 'पक्ष अनुपात',
  L10nKey.text: 'टेक्स्ट',
  L10nKey.addText: 'टेक्स्ट जोड़ें',
  L10nKey.captions: 'कैप्शन',
  L10nKey.addCaptions: 'कैप्शन जोड़ें',
  L10nKey.font: 'फ़ॉन्ट',
  L10nKey.textStyle: 'टेक्स्ट शैली',
  L10nKey.audio: 'ऑडियो',
  L10nKey.addAudio: 'ऑडियो जोड़ें',
  L10nKey.music: 'संगीत',
  L10nKey.voiceover: 'वॉयसओवर',
  L10nKey.volume: 'आवाज़ का स्तर',
  L10nKey.mute: 'म्यूट करें',
  L10nKey.fadeIn: 'फ़ेड इन',
  L10nKey.fadeOut: 'फ़ेड आउट',
  L10nKey.extractAudio: 'ऑडियो निकालें',
  L10nKey.beauty: 'ब्यूटी',
  L10nKey.retouch: 'रीटच',
  L10nKey.makeup: 'मेकअप',
  L10nKey.export: 'एक्सपोर्ट करें',
  L10nKey.exportVideo: 'वीडियो एक्सपोर्ट करें',
  L10nKey.resolution: 'रिज़ॉल्यूशन',
  L10nKey.frameRate: 'फ़्रेम दर',
  L10nKey.quality: 'गुणवत्ता',
  L10nKey.exporting: 'एक्सपोर्ट हो रहा है…',
  L10nKey.exportComplete: 'एक्सपोर्ट पूरा हो गया',
  L10nKey.share: 'साझा करें',
  L10nKey.settings: 'सेटिंग',
  L10nKey.language: 'भाषा',
  L10nKey.accessibility: 'सुगम्यता',
  L10nKey.largeText: 'बड़ा टेक्स्ट',
  L10nKey.reduceMotion: 'गति कम करें',
  L10nKey.save: 'सहेजें',
  L10nKey.cancel: 'रद्द करें',
  L10nKey.delete: 'हटाएँ',
  L10nKey.duplicate: 'प्रतिलिपि बनाएँ',
  L10nKey.rename: 'नाम बदलें',
  L10nKey.undo: 'पूर्ववत करें',
  L10nKey.redo: 'फिर से करें',
  L10nKey.done: 'हो गया',
  L10nKey.back: 'वापस',
  L10nKey.close: 'बंद करें',
  L10nKey.help: 'सहायता',
  L10nKey.loading: 'लोड हो रहा है…',
  L10nKey.retry: 'फिर कोशिश करें',
  L10nKey.deleteProjectConfirm: 'क्या \'{name}\' हटाएँ?',
  L10nKey.clipsSelected: '{count} क्लिप चुनी गईं',
  L10nKey.exportingPercent: '{percent}% एक्सपोर्ट हो रहा है',
  L10nKey.unsavedChanges: 'बिना सहेजे बदलाव',
  L10nKey.discard: 'छोड़ दें',
  L10nKey.keepEditing: 'संपादन जारी रखें',
};

/// The shipped catalog: every locale, every key.
const Map<TongLocale, Map<L10nKey, String>> tongCutStrings =
    <TongLocale, Map<L10nKey, String>>{
  TongLocale.en: enStrings,
  TongLocale.pa: paStrings,
  TongLocale.hi: hiStrings,
};
