import 'package:material_ui/material_ui.dart';

class LibraryPageControls extends StatelessWidget {
  const LibraryPageControls({
    super.key,
    required this.page,
    required this.count,
    required this.onChanged,
  });

  final int page, count;
  final ValueChanged<int> onChanged;

  @override
  Widget build(BuildContext context) => Row(
    mainAxisAlignment: MainAxisAlignment.end,
    children: [
      IconButton(
        tooltip: 'Previous page',
        onPressed: page == 0 ? null : () => onChanged(page - 1),
        icon: const Icon(Icons.chevron_left_rounded),
      ),
      Text('Page ${page + 1} of $count'),
      IconButton(
        tooltip: 'Next page',
        onPressed: page + 1 == count ? null : () => onChanged(page + 1),
        icon: const Icon(Icons.chevron_right_rounded),
      ),
    ],
  );
}
