/// A field path trimmed to its last two segments.
///
/// One rule for the rows and the summaries over them: the summary was saying
/// `autofill.uniqueIdentifier` while the line under it said
/// `data.arguments[1].autofill.uniqueIdentifier`, which is one fact wearing
/// two names on one screen. The first half of that path is wire plumbing.
String shortProperty(String property) {
  var parts = property.split('.');
  return parts.length <= 2
      ? property
      : parts.sublist(parts.length - 2).join('.');
}
