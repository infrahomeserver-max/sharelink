import 'package:material_ui/material_ui.dart';

import 'app_state.dart';
import 'progress.dart';
import 'theme.dart';
import 'transfer_tile.dart';

enum _Column {
  name('Name', Columns.name),
  device('Device', Columns.device),
  direction('Direction', Columns.direction),
  size('Size', Columns.size),
  progress('Progress', Columns.progress),
  speed('Speed', Columns.speed),
  status('Status', Columns.status),

  /// Two buttons wide. A third one moves below them.
  actions('', 0);

  const _Column(this.title, this.width);

  final String title;
  final double width;

  /// The first one goes first if there is no room. What it says is then below
  /// the name instead.
  static const lessImportant = [direction, device, size, speed, status];
}

/// All transfers in a compact list, with the same buttons as the cards.
class TransferTable extends StatelessWidget {
  const TransferTable({
    required this.state,
    required this.transfers,
    super.key,
  });

  final AppState state;
  final List<Transfer> transfers;

  @override
  Widget build(BuildContext context) => Card(
    clipBehavior: Clip.antiAlias,
    semanticContainer: false,
    child: LayoutBuilder(
      builder: (context, size) {
        final theme = Theme.of(context);
        final text = MediaQuery.textScalerOf(context);
        final touch =
            theme.materialTapTargetSize == MaterialTapTargetSize.padded;
        final button = touch ? Columns.touchButton : Columns.button;
        double width(_Column column) => column == _Column.actions
            ? 2 * button + Gap.tiny + 2 * Gap.tiny
            : text.scale(column.width);
        final shown = _Column.values.toSet();
        double needed() => shown.fold(0, (sum, column) => sum + width(column));
        for (final column in _Column.lessImportant) {
          if (needed() > size.maxWidth) shown.remove(column);
        }
        final columns = shown.toList();
        final table = Table(
          defaultVerticalAlignment: TableCellVerticalAlignment.middle,
          columnWidths: {
            for (final (i, column) in columns.indexed)
              i: column == _Column.name
                  ? const FlexColumnWidth()
                  : FixedColumnWidth(width(column)),
          },
          children: [
            TableRow(
              children: [
                for (final column in columns)
                  _Cell(
                    column: column,
                    child: Text(
                      column.title,
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                      style: theme.textTheme.bodySmall?.copyWith(
                        fontWeight: strong,
                        color: theme.colorScheme.onSurfaceVariant,
                      ),
                    ),
                  ),
              ],
            ),
            for (final transfer in transfers)
              TableRow(
                key: ValueKey(transfer.number),
                decoration: BoxDecoration(
                  border: Border(
                    top: BorderSide(color: theme.colorScheme.outlineVariant),
                  ),
                ),
                children: [
                  for (final column in columns)
                    ListenableBuilder(
                      listenable: transfer.moved,
                      builder: (context, _) => _Cell(
                        column: column,
                        child: _content(context, transfer, column, shown),
                      ),
                    ),
                ],
              ),
          ],
        );
        if (needed() <= size.maxWidth) return table;
        // Only with large text or in a tiny window.
        return _Sideways(width: needed(), child: table);
      },
    ),
  );

  Widget _content(
    BuildContext context,
    Transfer transfer,
    _Column column,
    Set<_Column> shown,
  ) {
    final theme = Theme.of(context);
    final colors = theme.colorScheme;
    final quiet = theme.textTheme.bodySmall?.copyWith(
      color: colors.onSurfaceVariant,
    );
    final failed = transfer.status == TransferStatus.failed;
    final explained =
        transfer.message.isNotEmpty && (failed || transfer.canCancel);
    Widget line(String text, {int lines = 1, TextStyle? style}) => Text(
      text,
      maxLines: lines,
      overflow: TextOverflow.ellipsis,
      style: style ?? quiet,
    );
    return switch (column) {
      _Column.name => Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          line(transfer.label, lines: 2, style: theme.textTheme.bodyMedium),
          if (_below(transfer, shown, explained: explained) case final below
              when below.isNotEmpty)
            line(below, lines: 4),
          // Why it does not go on. The cards say it too.
          if (explained)
            line(
              transferStatus(transfer),
              lines: 3,
              style: failed ? quiet?.copyWith(color: colors.error) : quiet,
            ),
        ],
      ),
      _Column.device => line(transfer.peer, lines: 2),
      _Column.direction => line(transfer.incoming ? 'Incoming' : 'Outgoing'),
      _Column.size => line(formatBytes(transfer.total)),
      _Column.progress => _progress(transfer, quiet),
      _Column.speed => line(_speed(transfer) ?? ''),
      _Column.status => Tooltip(
        message: transferStatus(transfer),
        child: line(
          _word(transfer),
          style: failed ? quiet?.copyWith(color: colors.error) : quiet,
        ),
      ),
      _Column.actions => Wrap(
        alignment: WrapAlignment.end,
        spacing: Gap.tiny,
        children: transferActions(context, state, transfer),
      ),
    };
  }

  /// What the columns say that are left out. The status is not needed if it is
  /// [explained] below.
  String _below(
    Transfer transfer,
    Set<_Column> shown, {
    required bool explained,
  }) => [
    if (!shown.contains(_Column.status) && !explained) _word(transfer),
    if (!shown.contains(_Column.device))
      '${transfer.incoming ? 'From' : 'To'} ${transfer.peer}'
    else if (!shown.contains(_Column.direction))
      transfer.incoming ? 'Incoming' : 'Outgoing',
    if (!shown.contains(_Column.size)) formatBytes(transfer.total),
    if (!shown.contains(_Column.speed)) ?_speed(transfer),
  ].join(' · ');

  Widget _progress(Transfer transfer, TextStyle? style) {
    final arrived =
        transfer.status == TransferStatus.finished ||
        transfer.status == TransferStatus.saving;
    final fraction = arrived ? 1.0 : transfer.fraction;
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      spacing: Gap.tiny,
      children: [
        Percent(fraction: fraction, style: style),
        if (transfer.canCancel)
          ProgressBar(
            fraction: fraction,
            label: transfer.label,
            moving: transfer.status == TransferStatus.running,
            height: Sizes.thinBar,
          ),
      ],
    );
  }

  String? _speed(Transfer transfer) {
    final speed = transfer.speed;
    if (speed == null || transfer.status != TransferStatus.running) return null;
    return '${formatBytes(speed.round())}/s';
  }

  String _word(Transfer transfer) => switch (transfer.status) {
    TransferStatus.running => transfer.incoming ? 'Receiving' : 'Sending',
    TransferStatus.waiting => 'Waiting',
    TransferStatus.paused => 'Paused',
    TransferStatus.saving => 'Saving',
    TransferStatus.finished => transfer.incoming ? 'Received' : 'Sent',
    TransferStatus.failed => 'Stopped',
  };
}

class _Cell extends StatelessWidget {
  const _Cell({required this.child, required this.column});

  final Widget child;
  final _Column column;

  @override
  Widget build(BuildContext context) => Padding(
    padding: EdgeInsetsDirectional.fromSTEB(
      // Away from the edge of the card.
      column == _Column.name ? Gap.medium : Gap.tiny,
      Gap.small,
      Gap.tiny,
      Gap.small,
    ),
    child: child,
  );
}

/// Scrolls sideways, with a bar that a mouse can move.
class _Sideways extends StatefulWidget {
  const _Sideways({required this.width, required this.child});

  final double width;
  final Widget child;

  @override
  State<_Sideways> createState() => _SidewaysState();
}

class _SidewaysState extends State<_Sideways> {
  final _scroll = ScrollController();

  @override
  void dispose() {
    _scroll.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) => Scrollbar(
    controller: _scroll,
    thumbVisibility: true,
    child: SingleChildScrollView(
      controller: _scroll,
      scrollDirection: Axis.horizontal,
      child: SizedBox(width: widget.width, child: widget.child),
    ),
  );
}
