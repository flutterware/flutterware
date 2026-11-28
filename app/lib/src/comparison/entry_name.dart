/// What a row is called and where it lives, out of its id and its label.
///
/// An id is `<file>#<name>`: the file a preview or a scenario is declared in,
/// then the function or the scenario's own name. The name is what a reader
/// knows it by — the label when the comparison recorded one, `Order placed`
/// for `demo/shop.dart#shopConfirmation` — and the file is where to go and
/// look. Titles used to print the whole id, which put
/// `test/scenarios/desktop/shop_window_test.dart#Order a cold brew on a laptop`
/// in the heading of the one page about that flow.
({String name, String file}) comparedName(String id, {String? label}) {
  var hash = id.indexOf('#');
  return (
    name: label ?? (hash < 0 ? id : id.substring(hash + 1)),
    file: hash < 0 ? '' : id.substring(0, hash),
  );
}
