import 'package:flutterware/comparison_report.dart';
import 'package:material_ui/material_ui.dart';

import '../../ui/popover.dart';
import '../../ui/popover_menu.dart';
import '../../ui/tappable.dart';
import '../../ui/theme.dart';
import '../causes.dart';
import '../comparison_controller.dart';
import '../rules.dart';

/// What *kind* of change this branch made, above both panes.
///
/// **Not the counts.** The receipt strip directly above already says
/// `7 changed · 9 unchanged`, and drawing them twice was the first thing
/// building this got wrong — worse, the two disagreed, because a scenario
/// half counts flows in the list and the channels live on the steps inside
/// them: three numbers with two meanings on one screen. So this says only
/// what the receipt cannot — which channels spoke, which stayed silent, and
/// what the findings are mostly made of.
///
/// **Full width, in the header slot**, because the files tab already puts
/// `0 files +0 -0` there and because a verdict is about both panes. Drawn
/// inside the 320px index instead, the chips wrap to a second row, the shape
/// line truncates and it costs the list ~110px of height.
///
/// **Counted over findings, never over every row.** A comparison is hundreds
/// of rows and a handful of findings, so everything here is O(findings) by
/// construction — the same reason `ComparisonIndex.ok` is a scan rather than a
/// built list.
class ComparisonVerdict extends StatelessWidget {
  const ComparisonVerdict({
    super.key,
    required this.findings,
    required this.unit,
    this.newCount,
    this.rules = const [],
    this.onToggle,
    this.only,
    this.onOnly,
    this.screens,
    this.screenUnit,
    this.hiddenCauses = const [],
    this.onToggleCause,
  });

  /// The things whose channels are counted. For the scenario half these are
  /// its **steps**, not its flows: a flow's verdict is a roll-up, and the
  /// channels live underneath it.
  final List<ComparedItem> findings;

  /// What one of [findings] is called, singular — `step`, `entry`.
  ///
  /// The counts here are over these and the receipt strip's are over what the
  /// list shows, so the noun is the thing that keeps a reader from reading one
  /// as the other.
  final String unit;

  /// How many rows the list shows were not in the previous comparison. Null
  /// before there has ever been one, which is not the same as zero and must
  /// not read as it.
  final int? newCount;

  /// What this reader has excluded. Every one of them is drawn, struck
  /// through, carrying the count it is suppressing — a rule you cannot see is
  /// a rule that lies to you on the next comparison.
  final List<ComparisonRule> rules;

  /// Null draws the chips as labels rather than as controls, which is what v1
  /// did: a chip that looks pressable and is not is worse than one that does
  /// not.
  final ValueChanged<ComparisonRule>? onToggle;

  /// The channel the list is narrowed to, whose chip is drawn picked.
  final String? only;

  /// Narrows the list to a channel, or widens it again when it already is.
  /// Null with [onToggle] null too draws the chips as labels.
  final ValueChanged<String>? onOnly;

  /// The rows the list shows, which the shared change is counted over: a
  /// change that rides five steps of one flow is in one flow. Null reads each
  /// of [findings] as a row.
  final List<ComparedFinding>? screens;

  /// What one of [screens] is called, singular. Null is [unit].
  final String? screenUnit;

  /// The shared changes this reader has hidden.
  final List<ChangeCause> hiddenCauses;

  /// Hides a shared change, or shows it again.
  final ValueChanged<ChangeCause>? onToggleCause;

  /// The verdict of one [ComparisonHalf], built the same wherever the half is
  /// drawn — the panel and the exported page alike.
  ///
  /// The scenario half's findings are its **steps**, not its flows: a flow's
  /// verdict is a roll-up of the steps inside it, and the channels live on the
  /// steps. Counting flows would say `7 findings` and then be unable to name a
  /// single channel.
  static ComparisonVerdict ofHalf(ComparisonHalf half) {
    var findings = switch (half.kind) {
      ComparisonHalfKind.previews || ComparisonHalfKind.pages => [
        for (var row in half.rows)
          if (row.state.isFinding) row,
      ],
      ComparisonHalfKind.scenarios => [
        for (var scenario in half.scenarios)
          for (var step in scenario.items)
            if (step.state.isFinding) step,
      ],
    };
    return ComparisonVerdict(
      findings: findings,
      rules: half.rules,
      onToggle: half.toggleRule,
      only: half.only,
      onOnly: half.toggleOnly,
      hiddenCauses: half.hiddenCauses,
      onToggleCause: half.toggleCause,
      screens: switch (half.kind) {
        ComparisonHalfKind.previews => [
          for (var row in half.rows)
            if (row.state.isFinding)
              ComparedFinding(
                id: row.id,
                half: ComparedHalfKind.previews,
                state: row.state,
                preview: row,
              ),
        ],
        ComparisonHalfKind.scenarios => [
          for (var scenario in half.scenarios)
            if (scenario.state.isFinding)
              ComparedFinding(
                id: scenario.scenario,
                half: ComparedHalfKind.scenarios,
                state: scenario.state,
                scenario: scenario,
              ),
        ],
        ComparisonHalfKind.pages => [
          for (var row in half.rows)
            if (row.state.isFinding)
              ComparedFinding(
                id: row.id,
                half: ComparedHalfKind.pages,
                state: row.state,
                page: row,
              ),
        ],
      },
      screenUnit: switch (half.kind) {
        ComparisonHalfKind.previews => 'entry',
        ComparisonHalfKind.scenarios => 'flow',
        ComparisonHalfKind.pages => 'page',
      },
      unit: switch (half.kind) {
        ComparisonHalfKind.previews => 'entry',
        ComparisonHalfKind.scenarios => 'step',
        ComparisonHalfKind.pages => 'page',
      },
      newCount: switch (half.previousFindingIds) {
        var previous? => switch (half.kind) {
          ComparisonHalfKind.previews || ComparisonHalfKind.pages =>
            half.rows
                .where(
                  (row) => row.state.isFinding && !previous.contains(row.id),
                )
                .length,
          ComparisonHalfKind.scenarios =>
            half.scenarios
                .where(
                  (scenario) =>
                      scenario.state.isFinding &&
                      !previous.contains(scenario.scenario),
                )
                .length,
        },
        null => null,
      },
    );
  }

  static const _channels = ['pixels', 'tree', 'texts', 'events'];

  /// Subchannel keys are prefixed so one map can hold both without a
  /// subchannel named `tree` ever colliding with the channel called `tree`.
  static const _subPrefix = 'events/';

  /// A system delta counts toward the `events/system` row and nothing above
  /// it. It cannot make a finding ([EventChannel.significant]), so an `events`
  /// chip that counted it would claim more steps than the list shows — the
  /// subchannel row keeps the count.
  static List<String> _facetsOf(ChannelDelta delta) => [
    if (!_isSystem(delta)) delta.channel,
    if (delta.subchannel case var sub?) '$_subPrefix$sub',
  ];

  static bool _isSystem(ChannelDelta delta) =>
      delta.channel == 'events' &&
      delta.subchannel == EventChannel.systemSubchannel;

  @override
  Widget build(BuildContext context) {
    var colors = context.colors;

    var set = RuleSet(rules);
    // Built **once**. `deltas` allocates a `ChannelDelta` per difference, and
    // this walked it three times over — for the counts, again inside
    // `hidesAll`, and a third time inside `visible` — in a build that runs
    // once per row as a comparison streams in. `ComparisonIndex.ok`'s own
    // docstring is about this shape.
    //
    // A tree read by two versions of the walk is left out here, ahead of
    // everything: it cannot make a finding (`TreeChannel.significant`), and a
    // `tree` chip counting it would claim a channel spoke that the verdict
    // did not listen to. The detail pages still draw it.
    var perFinding = [
      for (var item in findings)
        [
          for (var delta in item.deltas)
            if (delta.channel != 'tree' || !(item.tree?.skewed ?? false)) delta,
        ],
    ];

    // Counted twice on purpose. `fired` is what a reader can still see, and is
    // what the chips read; `total` ignores every rule, and is what an excluded
    // chip has to show — a chip reading `0` is one nobody would ever turn back
    // on, which `CountBadge`'s own doc is about.
    var fired = <String, int>{};
    var total = <String, int>{};
    var hidden = 0;
    for (var (index, deltas) in perFinding.indexed) {
      var covered = causesHide(hiddenCauses, findings[index]);
      var seen = <String>{};
      var seenAll = <String>{};
      // The signal is what decides `hidden` — system chatter can neither make
      // a finding nor keep one visible, so it is left out of both sides of
      // the ledger, the same arithmetic `RuleSet.hidesAll` runs.
      var signal = 0;
      var signalHidden = 0;
      for (var delta in deltas) {
        var system = _isSystem(delta);
        if (!system) signal++;
        seenAll.addAll(_facetsOf(delta));
        if (set.hides(delta)) {
          if (!system) signalHidden++;
          continue;
        }
        seen.addAll(_facetsOf(delta));
      }
      for (var key in seenAll) {
        total[key] = (total[key] ?? 0) + 1;
      }
      // The chips count what the list shows.
      if (!covered) {
        for (var key in seen) {
          fired[key] = (fired[key] ?? 0) + 1;
        }
      }
      // A finding with no deltas at all is never hidden: `added` and `broke`
      // say something no channel does, and a rule about channels has no
      // opinion about them.
      if (covered || (signal > 0 && signal == signalHidden)) hidden++;
    }

    var quiet = [
      for (var channel in _channels)
        if (!total.containsKey(channel)) channel,
    ];
    // What the list still shows, and the change most of it shares.
    var listed = [
      for (var screen
          in screens ??
              [
                for (var item in findings)
                  ComparedFinding(
                    id: item.id,
                    half: ComparedHalfKind.previews,
                    state: item.state,
                    preview: item,
                  ),
              ])
        if (!_dropped(screen, set)) screen,
    ];
    // A flow stays listed for its other changes, and still wears the one
    // already hidden: offered again, its Hide would show it.
    var shared = sharedCauses(listed)
        .where(
          (cause) => !hiddenCauses.any((held) => held.words == cause.words),
        )
        .firstOrNull;
    var inForce = rules.length + hiddenCauses.length;
    if (total.isEmpty && only == null) return const SizedBox.shrink();
    return Padding(
      padding: const EdgeInsets.fromLTRB(
        FwSpacing.xl,
        FwSpacing.md,
        FwSpacing.xl,
        FwSpacing.md,
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          // The four channels report, and a tap narrows the list to one.
          // Hiding lives in the Filter popover.
          // Subchannels used to sit here as sibling chips — ten equal-weight
          // pills, a hierarchy drawn as a list — and the row was unreadable.
          Row(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Expanded(
                // `Wrap`, not `Row`: this header is as wide as the window,
                // and a window can be narrow. The files tab's own strip
                // learned this the hard way and says so in its docstring.
                child: Wrap(
                  crossAxisAlignment: WrapCrossAlignment.center,
                  spacing: FwSpacing.sm,
                  runSpacing: FwSpacing.xs,
                  children: [
                    for (var channel in _channels)
                      // A narrowed channel keeps its chip even once nothing
                      // is left on it: it is the way back to the whole list.
                      if (total.containsKey(channel) || only == channel)
                        _ChannelCount(
                          label: channel,
                          count: fired[channel] ?? 0,
                          hiddenCount: total[channel] ?? 0,
                          unit: unit,
                          excluded: set.has('channel', channel),
                          picked: only == channel,
                          onTap: _chipTap(
                            channel,
                            excluded: set.has('channel', channel),
                          ),
                        ),
                    if (newCount case var count? when count > 0)
                      Tooltip(
                        message: 'Not in the previous comparison',
                        waitDuration: const Duration(milliseconds: 400),
                        child: Text(
                          '$count new',
                          style: context.type.caption.copyWith(
                            color: colors.amber,
                          ),
                        ),
                      ),
                  ],
                ),
              ),
              if (onToggle case var toggle?) ...[
                const Gap(FwSpacing.sm),
                _FilterButton(
                  rules: rules,
                  hiddenCauses: hiddenCauses,
                  onToggleCause: onToggleCause,
                  totals: total,
                  set: set,
                  unit: unit,
                  onToggle: toggle,
                ),
              ],
            ],
          ),
          if (hidden > 0) ...[
            const Gap(FwSpacing.xs),
            Text(
              '${plural(hidden, unit)} hidden by '
              '${plural(inForce, 'rule')}',
              style: context.type.caption.copyWith(color: colors.amber),
            ),
          ],
          if (findings.isNotEmpty && quiet.isNotEmpty) ...[
            const Gap(FwSpacing.xs),
            // The strongest line the comparison can print, and no chip can
            // say it: every finding here was invisible to a screenshot.
            Text(
              'no changes on ${_list(quiet)}',
              style: context.type.caption.copyWith(color: colors.mut),
            ),
          ],
          // Only when one change is in **most** of what is listed. The line
          // answers *is this one thing or many*, so a change in two rows of
          // fifty answers "many" — and printing it puts the biggest minority
          // cluster where a reader looks for the story. Below a majority the
          // honest summary is silence: the chips said how much there is, and
          // the list is where a set of unrelated findings gets read.
          if (shared != null && shared.findings.length * 2 > listed.length) ...[
            const Gap(FwSpacing.xs),
            _SharedChange(
              shared,
              of: listed.length,
              unit: screenUnit ?? unit,
              // No button that would leave every row where it is.
              onHide:
                  onToggleCause == null ||
                      !listed.any(
                        (screen) =>
                            _changed(screen)
                                .any((item) => causesHide([shared], item)),
                      )
                  ? null
                  : () => onToggleCause!(shared),
            ),
          ],
        ],
      ),
    );
  }

  /// What [screen] changed: the entry, or the flow's changed steps.
  static List<ComparedItem> _changed(ComparedFinding screen) => [
    ?screen.preview,
    for (var step in screen.scenario?.items ?? const <ComparedItem>[])
      if (step.state.isFinding) step,
  ];

  /// Whether the list drops [screen]: each of its changed items is hidden.
  bool _dropped(ComparedFinding screen, RuleSet set) {
    var items = _changed(screen);
    return items.isNotEmpty &&
        items.every(
          (item) => set.hidesAll(item) || causesHide(hiddenCauses, item),
        );
  }

  /// A hidden channel's chip brings it back; any other narrows the list.
  VoidCallback? _chipTap(String channel, {required bool excluded}) {
    if (excluded) {
      var toggle = onToggle;
      return toggle == null
          ? null
          : () => toggle(ComparisonRule.on('channel', channel));
    }
    var narrow = onOnly;
    return narrow == null ? null : () => narrow(channel);
  }

  /// `pixels, tree or texts` — the last join is a word, because this is read
  /// as a sentence rather than scanned as a list.
  static String _list(List<String> names) => switch (names.length) {
    0 => '',
    1 => names.single,
    _ => '${names.sublist(0, names.length - 1).join(', ')} or ${names.last}',
  };
}

/// `1 entry`, `10 entries`, `2 steps` — the strip was printing `10 entrys`.
String plural(int count, String unit) {
  var word = count == 1
      ? unit
      : unit.endsWith('y')
      ? '${unit.substring(0, unit.length - 1)}ies'
      : '${unit}s';
  return '$count $word';
}

/// Whether these are many problems or one problem many times.
///
/// The only question on this strip the chips cannot answer. `events · 11
/// steps` says eleven steps have something to say; it cannot say whether that
/// is eleven regressions or one fact repeated eleven times, and those are
/// completely different mornings. Without it a reader opens seven rows to find
/// out they were all the same thing, which is the skim-past-the-list failure
/// the whole strip exists to prevent.
///
/// The words are the findings list's own for a shared change, so the two
/// places name one change one way.
class _SharedChange extends StatelessWidget {
  const _SharedChange(
    this.cause, {
    required this.of,
    required this.unit,
    this.onHide,
  });

  final ChangeCause cause;

  /// How many rows are listed — the denominator that turns a count into a
  /// proportion. *All of them* and *4 of 11* are different situations and a
  /// bare count says neither.
  final int of;

  final String unit;

  /// Takes off the list the rows that look the same and only have this change.
  final VoidCallback? onHide;

  @override
  Widget build(BuildContext context) {
    var colors = context.colors;
    var count = cause.findings.length;
    // `all 11 flows` and `8 of 11 flows` are different news: the first says
    // there is one thing here, the second says there is one thing *and a few
    // others*, which is the reason to keep reading.
    var how = count >= of
        ? 'all ${plural(of, unit)}'
        : '$count of ${plural(of, unit)}';
    var line = Text.rich(
      TextSpan(
        children: [
          TextSpan(text: 'same change in $how: '),
          TextSpan(
            text: cause.words,
            style: TextStyle(color: colors.ink, fontWeight: FontWeight.w600),
          ),
        ],
      ),
      style: context.type.caption.copyWith(color: colors.mut),
      overflow: TextOverflow.ellipsis,
    );
    if (onHide == null) return line;
    return Row(
      children: [
        Flexible(child: line),
        const Gap(FwSpacing.sm),
        Tappable(
          onTap: onHide,
          child: Text(
            'Hide same pictures',
            style: context.type.caption.copyWith(color: colors.accentDark),
          ),
        ),
      ],
    );
  }
}

/// The knobs: what is hidden, and the channel tree to hide more.
///
/// The chip row reports; this is where a reader *changes* what the list
/// shows. Rules authored anywhere — a chip, the shape line's Hide, a delta
/// row's ladder — land in the same ledger here, each with an undo, so a
/// filter in force is never more than one click from visible.
class _FilterButton extends StatelessWidget {
  const _FilterButton({
    required this.rules,
    required this.hiddenCauses,
    required this.onToggleCause,
    required this.totals,
    required this.set,
    required this.unit,
    required this.onToggle,
  });

  final List<ComparisonRule> rules;
  final List<ChangeCause> hiddenCauses;
  final ValueChanged<ChangeCause>? onToggleCause;

  /// Findings per channel (`pixels`) and per event subchannel
  /// (`events/system`), ignoring every rule — an excluded row keeps the count
  /// it is hiding.
  final Map<String, int> totals;
  final RuleSet set;
  final String unit;
  final ValueChanged<ComparisonRule> onToggle;

  @override
  Widget build(BuildContext context) {
    var colors = context.colors;
    var inForce = rules.length + hiddenCauses.length;
    return Popover(
      align: PopoverAlign.end,
      anchor: (context, controller) => Tappable(
        onTap: controller.toggle,
        borderRadius: BorderRadius.circular(context.radii.radius),
        child: Container(
          padding: const EdgeInsets.symmetric(
            horizontal: FwSpacing.md,
            vertical: 2,
          ),
          decoration: BoxDecoration(
            color: controller.isOpen || inForce > 0 ? colors.accentSoft : null,
            border: Border.all(color: colors.line),
            borderRadius: BorderRadius.circular(context.radii.radius),
          ),
          child: Text(
            inForce == 0 ? 'Filter' : 'Filter · $inForce',
            style: context.type.caption.copyWith(color: colors.ink),
          ),
        ),
      ),
      content: (context, controller) => PopoverMenuSurface(
        width: 320,
        child: SingleChildScrollView(
          child: Padding(
            padding: const EdgeInsets.all(FwSpacing.lg),
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: [
                if (inForce > 0) ...[
                  Text(
                    'HIDING',
                    style: context.type.micro.copyWith(color: colors.mut),
                  ),
                  const Gap(FwSpacing.xs),
                  for (var rule in rules)
                    _RuleRow(rule.label, onRemove: () => onToggle(rule)),
                  for (var cause in hiddenCauses)
                    _RuleRow(
                      cause.words,
                      onRemove: () => onToggleCause?.call(cause),
                    ),
                  const Gap(FwSpacing.md),
                ],
                Text(
                  'CHANNELS',
                  style: context.type.micro.copyWith(color: colors.mut),
                ),
                const Gap(FwSpacing.xs),
                // The events group is present whenever any subchannel spoke:
                // system does not count toward the channel — it cannot make a
                // finding — but its row is the one door to hiding the chatter
                // on detail pages, and a gate on the channel's own count
                // would close it exactly when system is all there is.
                for (var channel in ComparisonVerdict._channels)
                  if (totals.containsKey(channel) ||
                      (channel == 'events' && _subchannels.isNotEmpty)) ...[
                    _FacetRow(
                      label: channel,
                      count: totals[channel] ?? 0,
                      unit: unit,
                      excluded: set.has('channel', channel),
                      onToggle: () =>
                          onToggle(ComparisonRule.on('channel', channel)),
                    ),
                    if (channel == 'events')
                      for (var key in _subchannels)
                        _FacetRow(
                          label: key.substring(
                            ComparisonVerdict._subPrefix.length,
                          ),
                          count: totals[key]!,
                          unit: unit,
                          indented: true,
                          excluded: set.has(
                            'subchannel',
                            key.substring(ComparisonVerdict._subPrefix.length),
                          ),
                          onToggle: () => onToggle(
                            ComparisonRule.on(
                              'subchannel',
                              key.substring(
                                ComparisonVerdict._subPrefix.length,
                              ),
                            ),
                          ),
                        ),
                  ],
              ],
            ),
          ),
        ),
      ),
    );
  }

  /// Every subchannel the events channel actually produced, most-said first.
  /// `system` is the whole reason the tree goes a level down: it was 11 of 11
  /// findings here and 192 of 293 event differences on a consumer's suite,
  /// and it is a *sub*channel, so a row that stops at `events` cannot reach
  /// it.
  List<String> get _subchannels => [
    for (var key in totals.keys)
      if (key.startsWith(ComparisonVerdict._subPrefix)) key,
  ]..sort((a, b) => (totals[b] ?? 0).compareTo(totals[a] ?? 0));
}

/// One rule in force: what it hides, and the way out.
class _RuleRow extends StatelessWidget {
  const _RuleRow(this.label, {required this.onRemove});

  final String label;
  final VoidCallback onRemove;

  @override
  Widget build(BuildContext context) {
    var colors = context.colors;
    return Padding(
      padding: const EdgeInsets.only(bottom: FwSpacing.xs),
      child: Row(
        children: [
          Text('−', style: context.type.caption.copyWith(color: colors.mut)),
          const Gap(FwSpacing.sm),
          Expanded(
            child: Text(
              label,
              maxLines: 1,
              overflow: TextOverflow.ellipsis,
              style: context.type.caption.copyWith(color: colors.ink2),
            ),
          ),
          const Gap(FwSpacing.sm),
          Tappable(
            onTap: onRemove,
            child: Icon(Icons.close, size: 13, color: colors.mut),
          ),
        ],
      ),
    );
  }
}

/// A channel or subchannel row: shown or hidden, with the count it covers.
class _FacetRow extends StatelessWidget {
  const _FacetRow({
    required this.label,
    required this.count,
    required this.unit,
    required this.excluded,
    required this.onToggle,
    this.indented = false,
  });

  final String label;
  final int count;
  final String unit;
  final bool excluded;
  final VoidCallback onToggle;
  final bool indented;

  @override
  Widget build(BuildContext context) {
    var colors = context.colors;
    return Tappable(
      onTap: onToggle,
      child: Padding(
        padding: EdgeInsets.only(
          left: indented ? FwSpacing.xl : 0,
          top: 3,
          bottom: 3,
        ),
        child: Row(
          children: [
            Icon(
              excluded
                  ? Icons.check_box_outline_blank
                  : Icons.check_box_outlined,
              size: 15,
              color: excluded ? colors.mut3 : colors.ink2,
            ),
            const Gap(FwSpacing.sm),
            Expanded(
              child: Text(
                label,
                style: context.type.caption.copyWith(
                  color: excluded ? colors.mut : colors.ink,
                ),
              ),
            ),
            Text(
              plural(count, unit),
              style: context.type.micro.copyWith(color: colors.mut2),
            ),
          ],
        ),
      ),
    );
  }
}

/// A channel, its count, and whether it is being looked at.
///
/// A picked chip is the one the list is narrowed to. An excluded chip is struck through and keeps the count it is **hiding**,
/// not the zero it is showing: *"Off recedes rather than disappears — the
/// count is still the reason a reader would turn it back on."*
class _ChannelCount extends StatelessWidget {
  const _ChannelCount({
    required this.label,
    required this.count,
    required this.hiddenCount,
    required this.unit,
    required this.excluded,
    required this.picked,
    this.onTap,
  });

  final String label;

  /// How many are visible under the rules in force.
  final int count;

  /// How many there are when nothing is excluded.
  final int hiddenCount;

  final String unit;
  final bool excluded;
  final bool picked;
  final VoidCallback? onTap;

  @override
  Widget build(BuildContext context) {
    var colors = context.colors;
    var shown = excluded ? hiddenCount : count;
    // A channel emptied *by a rule* is not a channel that was silent, and the
    // two must not read alike: `events · 0 steps` in full ink asserts the
    // events channel found nothing, when what happened is that everything it
    // found was on a subchannel this reader excluded.
    var emptied = !excluded && count == 0 && hiddenCount > 0;
    var chip = Container(
      padding: const EdgeInsets.symmetric(
        horizontal: FwSpacing.sm,
        vertical: 2,
      ),
      decoration: BoxDecoration(
        color: picked
            ? colors.accentSoft
            : excluded
            ? colors.panel2
            : null,
        borderRadius: BorderRadius.circular(context.radii.radius),
        border: Border.all(color: picked ? colors.accentDark : colors.line),
      ),
      child: Row(
        mainAxisSize: MainAxisSize.min,
        children: [
          if (excluded) ...[
            Text('−', style: context.type.micro.copyWith(color: colors.mut)),
            const Gap(FwSpacing.xs),
          ],
          Text(
            '$label · ${plural(shown, unit)}',
            style: context.type.micro.copyWith(
              color: excluded || emptied ? colors.mut : colors.ink2,
              decoration: excluded ? TextDecoration.lineThrough : null,
            ),
          ),
          if (excluded || picked) ...[
            const Gap(FwSpacing.xs),
            Icon(Icons.close, size: 11, color: colors.mut),
          ],
        ],
      ),
    );
    if (onTap == null) return chip;
    return Tooltip(
      message: excluded
          ? 'Show $label again'
          : picked
          ? 'Show every change'
          : 'Show only $label changes',
      waitDuration: const Duration(milliseconds: 400),
      child: Tappable(onTap: onTap, child: chip),
    );
  }
}
