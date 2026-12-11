import 'package:flutter/widgets.dart';

/// A pure Flutter, zero-dependency InheritedNotifier provider.
class CustomChangeNotifierProvider<T extends ChangeNotifier> extends InheritedNotifier<T> {
  const CustomChangeNotifierProvider({
    super.key,
    required T notifier,
    required super.child,
  }) : super(notifier: notifier);

  /// Subscribes the calling widget to rebuild when [notifier] changes.
  static T of<T extends ChangeNotifier>(BuildContext context) {
    final provider = context.dependOnInheritedWidgetOfExactType<CustomChangeNotifierProvider<T>>();
    assert(provider != null, 'No CustomChangeNotifierProvider found for type $T in context');
    return provider!.notifier!;
  }

  /// Safely subscribes the calling widget to rebuild when [notifier] changes,
  /// or returns null if not present in the widget tree.
  static T? maybeOf<T extends ChangeNotifier>(BuildContext context) {
    final provider = context.dependOnInheritedWidgetOfExactType<CustomChangeNotifierProvider<T>>();
    return provider?.notifier;
  }

  /// Reads [notifier] without subscribing to rebuilds.
  static T read<T extends ChangeNotifier>(BuildContext context) {
    final provider = context.getInheritedWidgetOfExactType<CustomChangeNotifierProvider<T>>();
    assert(provider != null, 'No CustomChangeNotifierProvider found for type $T in context');
    return provider!.notifier!;
  }
}

/// A pure Flutter widget that listens to a provider [T] and rebuilds via its builder.
class CustomConsumer<T extends ChangeNotifier> extends StatelessWidget {
  final Widget Function(BuildContext context, T provider, Widget? child) builder;
  final Widget? child;

  const CustomConsumer({
    super.key,
    required this.builder,
    this.child,
  });

  @override
  Widget build(BuildContext context) {
    final provider = CustomChangeNotifierProvider.of<T>(context);
    return builder(context, provider, child);
  }
}

/// Granular selector widget that only rebuilds when [selector] produces a
/// value `!=` the previously built value, preventing full-screen rebuild storms.
class CustomSelector<T extends ChangeNotifier, S> extends StatefulWidget {
  final S Function(T provider) selector;
  final Widget Function(BuildContext context, S value, Widget? child) builder;
  final Widget? child;

  const CustomSelector({
    super.key,
    required this.selector,
    required this.builder,
    this.child,
  });

  @override
  State<CustomSelector<T, S>> createState() => _CustomSelectorState<T, S>();
}

class _CustomSelectorState<T extends ChangeNotifier, S>
    extends State<CustomSelector<T, S>> {
  T? _notifier;
  late S _value;
  Widget? _cachedWidget;
  bool _hasValue = false;

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    final nextNotifier = CustomChangeNotifierProvider.read<T>(context);
    if (!identical(_notifier, nextNotifier)) {
      _notifier?.removeListener(_onNotifierChanged);
      _notifier = nextNotifier;
      _notifier!.addListener(_onNotifierChanged);
      _value = widget.selector(nextNotifier);
      _hasValue = true;
      _cachedWidget = null;
    }
  }

  void _onNotifierChanged() {
    final notifier = _notifier;
    if (notifier == null || !mounted) return;
    final nextValue = widget.selector(notifier);
    if (!_hasValue || nextValue != _value) {
      setState(() {
        _value = nextValue;
        _hasValue = true;
        _cachedWidget = null;
      });
    }
  }

  @override
  void dispose() {
    _notifier?.removeListener(_onNotifierChanged);
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    return _cachedWidget ??= widget.builder(context, _value, widget.child);
  }
}

/// Helper to nest multiple custom providers cleanly at root.
class CustomMultiProvider extends StatelessWidget {
  final List<Widget Function(Widget child)> providers;
  final Widget child;

  const CustomMultiProvider({
    super.key,
    required this.providers,
    required this.child,
  });

  @override
  Widget build(BuildContext context) {
    Widget current = child;
    for (final providerFn in providers.reversed) {
      current = providerFn(current);
    }
    return current;
  }
}
