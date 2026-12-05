import 'package:flutter/widgets.dart';

/// `IndexedStack` qui ne construit un enfant qu'à sa première ouverture, puis
/// le garde en vie (état, défilement, recherche) comme un `IndexedStack`.
/// Les onglets jamais ouverts ne lancent donc aucune requête.
class LazyIndexedStack extends StatefulWidget {
  const LazyIndexedStack({
    super.key,
    required this.index,
    required this.builders,
  });

  final int index;
  final List<WidgetBuilder> builders;

  @override
  State<LazyIndexedStack> createState() => _LazyIndexedStackState();
}

class _LazyIndexedStackState extends State<LazyIndexedStack> {
  late final Set<int> _built = {widget.index};

  @override
  void didUpdateWidget(LazyIndexedStack old) {
    super.didUpdateWidget(old);
    _built.add(widget.index);
  }

  @override
  Widget build(BuildContext context) {
    return IndexedStack(
      index: widget.index,
      children: [
        for (var i = 0; i < widget.builders.length; i++)
          _built.contains(i)
              ? widget.builders[i](context)
              : const SizedBox.shrink(),
      ],
    );
  }
}
