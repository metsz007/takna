/// Per-reminder vibration patterns. One shared catalog for the picker; the
/// actual timing arrays live in MainActivity.kt (native, where Vibrator is).
/// key == null is "Default" (a standard repeating buzz) and is not listed.
// ponytail: no `iosFile` field — Android-only (MEMORY.md). iOS vibration is
// a different mechanism (critical-alert / UNNotificationSound); add the
// field only when iOS is on the table.
const vibeCatalog = <({String key, String label})>[
  (key: 'gentle', label: 'Gentle'),
  (key: 'strong', label: 'Strong'),
  (key: 'none', label: 'None'),
];

/// UI label for [key]; "Default" for null or any unknown key. Pure, never
/// throws — the trust boundary for a stale/hand-edited vibeKey.
String vibeLabelFor(String? key) {
  for (final v in vibeCatalog) {
    if (v.key == key) return v.label;
  }
  return 'Default';
}
