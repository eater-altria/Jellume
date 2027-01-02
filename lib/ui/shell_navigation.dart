part of 'mobile_shell.dart';

class _ShellNavigation {
  const _ShellNavigation(
    this.selected,
    this.onSelect, {
    required this.liveLens,
  });

  final _ShellTab selected;
  final ValueChanged<_ShellTab> onSelect;
  final bool liveLens;

  void _selectIndex(int index) => onSelect(_ShellTab.values[index]);

  Widget rail(BuildContext context) => Padding(
    padding: const EdgeInsets.fromLTRB(12, 12, 0, 20),
    child: Glass(
      effect: GlassEffect.scrollOverlay,
      prominent: true,
      padding: const EdgeInsets.symmetric(vertical: 18),
      child: NavigationRail(
        scrollable: true,
        backgroundColor: Colors.transparent,
        selectedIndex: selected.index,
        labelType: NavigationRailLabelType.all,
        onDestinationSelected: _selectIndex,
        destinations: [
          for (final tab in _ShellTab.values)
            NavigationRailDestination(
              icon: Icon(tab.icon),
              label: Text(tab.label(context)),
            ),
        ],
      ),
    ),
  );

  Widget bottom(BuildContext context) => _tabBar(context);

  Widget _tabBar(BuildContext context, {JellumeStrip? strip}) => JellumeTabs(
    tabs: [
      for (final tab in _ShellTab.values)
        (icon: tab.icon, label: tab.label(context)),
    ],
    selected: selected.index,
    onSelect: _selectIndex,
    liveLens: liveLens,
    strip: strip,
    keyboardInset: strip == null ? 0 : MediaQuery.viewInsetsOf(context).bottom,
  );

  Widget vertical(BuildContext context, liquid.GlassVerticalBarData bar) =>
      _tabBar(context, strip: bar);
}
