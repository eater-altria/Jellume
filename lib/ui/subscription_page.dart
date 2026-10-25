import 'package:flutter/material.dart';
import 'package:url_launcher/url_launcher.dart';
import '../core/subscription/config.dart';
import '../core/subscription/controller.dart';
import '../core/subscription/models.dart';
import '../l10n/strings.dart';
import 'components.dart';

class SubscriptionPage extends StatefulWidget {
  final SubscriptionController controller;
  const SubscriptionPage({super.key, required this.controller});
  @override
  State<SubscriptionPage> createState() => _SubscriptionPageState();
}

class _SubscriptionPageState extends State<SubscriptionPage> {
  String? _selected;
  bool _linkError = false;

  Future<void> _open(Uri uri) async {
    try {
      final opened = await launchUrl(uri, mode: LaunchMode.externalApplication);
      if (mounted) setState(() => _linkError = !opened);
    } catch (_) {
      if (mounted) setState(() => _linkError = true);
    }
  }

  @override
  Widget build(BuildContext context) => ListenableBuilder(
    listenable: widget.controller,
    builder: (context, _) {
      final c = widget.controller;
      final active = c.hasAccess;
      final plans = c.plans.where((p) => !c.hasLifetime && p.lifetime).toList();
      final selected =
          plans.where((p) => p.id == _selected).firstOrNull ??
          plans.firstOrNull;
      final privacy = SubscriptionConfig.legalUri(c.config.privacyUrl);
      final terms = SubscriptionConfig.legalUri(c.config.termsUrl);
      final title = !c.configured
          ? '购买服务尚未开放'
          : active
          ? c.hasLifetime
                ? '已永久解锁'
                : c.isAppTrial
                ? '7 天免费体验中'
                : c.snapshot?.trial == true
                ? '试用中'
                : '订阅有效'
          : '解锁 Jellume';
      return Scaffold(
        appBar: AppBar(title: Text(context.tr('购买'))),
        body: Ambient(
          child: SafeArea(
            child: Center(
              child: ConstrainedBox(
                constraints: const BoxConstraints(maxWidth: 600),
                child: ListView(
                  padding: const EdgeInsets.all(20),
                  children: [
                    Glass(
                      child: Column(
                        crossAxisAlignment: CrossAxisAlignment.stretch,
                        children: [
                          Text(
                            context.tr(title),
                            style: Theme.of(context).textTheme.headlineSmall,
                          ),
                          const SizedBox(height: 12),
                          Text(
                            context.tr(
                              '一次购买，永久解锁客户端的媒体浏览与播放功能。媒体内容和服务器需要自行提供。',
                            ),
                          ),
                          if (!c.configured) ...[
                            const SizedBox(height: 16),
                            Text(context.tr('此版本暂不可使用。请等待正式版本。')),
                          ] else if (c.hasLifetime) ...[
                            const SizedBox(height: 16),
                            Text(
                              context.tr(
                                active
                                    ? '永久解锁无需续费。如有原订阅，请在商店确认已关闭自动续费。'
                                    : '已购买永久解锁，请联网刷新购买状态。',
                              ),
                            ),
                          ] else if (c.isAppTrial) ...[
                            const SizedBox(height: 16),
                            Text(context.tr('7 天免费体验不会自动扣费，到期后需手动购买永久版。')),
                            if (c.snapshot?.expiresAt case final expiration?)
                              Text(
                                context.tr('有效期至 {0}', [
                                  '${MaterialLocalizations.of(context).formatFullDate(expiration.toLocal())} '
                                      '${MaterialLocalizations.of(context).formatTimeOfDay(TimeOfDay.fromDateTime(expiration.toLocal()))}',
                                ]),
                              ),
                          ] else if (active) ...[
                            if (c.snapshot?.expiresAt
                                case final expiration?) ...[
                              const SizedBox(height: 16),
                              Text(
                                context.tr('有效期至 {0}', [
                                  MaterialLocalizations.of(
                                    context,
                                  ).formatFullDate(expiration.toLocal()),
                                ]),
                              ),
                            ],
                            const SizedBox(height: 12),
                            Text(context.tr('可在商店管理或取消订阅。取消续费后，可使用至当前有效期结束。')),
                          ],
                        ],
                      ),
                    ),
                    if (c.supportsAppTrial && !c.hasLifetime && !active) ...[
                      const SizedBox(height: 16),
                      Glass(
                        child: Column(
                          crossAxisAlignment: CrossAxisAlignment.stretch,
                          children: [
                            Text(
                              context.tr(
                                c.hasClaimedAppTrial ? '免费体验已领取' : '先免费体验 7 天',
                              ),
                              style: Theme.of(context).textTheme.titleLarge,
                            ),
                            const SizedBox(height: 12),
                            Text(
                              context.tr(
                                '免费体验从 Apple 确认领取时开始，连续 7 天可使用媒体浏览与播放功能。恢复购买不会重新计时。',
                              ),
                            ),
                            const SizedBox(height: 8),
                            Text(context.tr('7 天免费体验不会自动扣费，到期后需手动购买永久版。')),
                            Text(context.tr('免费体验到期后，媒体浏览与播放将暂停，购买永久版可继续使用。')),
                            if (plans.firstOrNull case final lifetime?)
                              Text(
                                context.tr('永久版一次性价格：{0}', [lifetime.price]),
                              ),
                            const SizedBox(height: 12),
                            if (!c.hasClaimedAppTrial)
                              FilledButton(
                                onPressed: c.canStartAppTrial
                                    ? c.startAppTrial
                                    : null,
                                child: Text(context.tr('开始 7 天免费体验')),
                              )
                            else
                              Text(context.tr('请刷新或恢复购买以验证体验状态；体验到期后需购买永久版。')),
                            if (!c.busy &&
                                !c.hasClaimedAppTrial &&
                                !c.canStartAppTrial)
                              Text(
                                context.tr(
                                  plans.isNotEmpty
                                      ? '免费体验商品暂未加载。请刷新购买状态，或完全退出 App 后重试。永久版仍可购买。'
                                      : '免费体验与购买服务暂不可用，请刷新后重试。',
                                ),
                              ),
                          ],
                        ),
                      ),
                    ],
                    if (c.configured &&
                        !c.hasLifetime &&
                        (!active || plans.isNotEmpty)) ...[
                      const SizedBox(height: 16),
                      if (c.busy && !c.loaded)
                        const Center(child: CircularProgressIndicator()),
                      RadioGroup<String>(
                        groupValue: selected?.id,
                        onChanged: (id) {
                          if (!c.busy) setState(() => _selected = id);
                        },
                        child: Column(
                          children: [
                            for (final plan in plans)
                              Padding(
                                padding: const EdgeInsets.only(bottom: 12),
                                child: Glass(
                                  padding: EdgeInsets.zero,
                                  child: RadioListTile<String>(
                                    value: plan.id,
                                    enabled: !c.busy,
                                    title: Text(
                                      plan.title,
                                      maxLines: 3,
                                      overflow: TextOverflow.ellipsis,
                                    ),
                                    subtitle: Padding(
                                      padding: const EdgeInsets.only(top: 8),
                                      child: Column(
                                        crossAxisAlignment:
                                            CrossAxisAlignment.start,
                                        children: [
                                          Text(
                                            plan.price,
                                            style: Theme.of(
                                              context,
                                            ).textTheme.titleLarge,
                                          ),
                                          Text(context.tr('一次购买，永久解锁')),
                                        ],
                                      ),
                                    ),
                                  ),
                                ),
                              ),
                          ],
                        ),
                      ),
                      if (!c.busy && plans.isEmpty)
                        Text(context.tr('暂无可用套餐，请稍后重试。')),
                      if (!c.config.hasLegalLinks)
                        Text(context.tr('暂时无法购买，请稍后重试。')),
                      if (active &&
                          !c.isAppTrial &&
                          selected?.lifetime == true) ...[
                        const SizedBox(height: 12),
                        Text(context.tr('购买永久解锁不会自动取消现有订阅，请在商店关闭原订阅的自动续费。')),
                      ],
                      const SizedBox(height: 12),
                      FilledButton(
                        onPressed:
                            selected != null && c.canPurchasePlan(selected.id)
                            ? () => c.purchase(selected.id)
                            : null,
                        child: Text(context.tr('永久解锁')),
                      ),
                      const SizedBox(height: 12),
                      Text(context.tr('一次性购买，无需续费。购买记录可通过同一商店账号恢复。')),
                    ],
                    if (c.busy && c.loaded) ...[
                      const SizedBox(height: 16),
                      const Center(child: CircularProgressIndicator()),
                    ],
                    if (c.problem case final problem?)
                      Padding(
                        padding: const EdgeInsets.symmetric(vertical: 16),
                        child: Text(
                          context.tr(switch (problem) {
                            BillingProblem.network => '无法验证购买状态，请检查网络后重试。',
                            BillingProblem.pending =>
                              c.isAppTrial
                                  ? '永久购买正在等待确认，7 天免费体验仍可使用。'
                                  : active
                                  ? '永久购买正在等待确认，现有订阅仍可使用。'
                                  : '付款正在等待确认，确认后将自动解锁。',
                            BillingProblem.trialExpired => '7 天免费体验已结束，请购买永久版。',
                            BillingProblem.noPurchase => '未找到有效购买，请确认当前商店账号。',
                            _ => '购买服务暂不可用，请稍后重试。',
                          }),
                        ),
                      ),
                    const SizedBox(height: 16),
                    Wrap(
                      alignment: WrapAlignment.center,
                      spacing: 8,
                      runSpacing: 8,
                      children: [
                        TextButton(
                          onPressed: c.configured && !c.busy ? c.restore : null,
                          child: Text(context.tr('恢复购买')),
                        ),
                        TextButton(
                          onPressed: c.configured && !c.busy ? c.refresh : null,
                          child: Text(context.tr('刷新购买状态')),
                        ),
                        TextButton(
                          onPressed: () =>
                              _open(c.config.managementUri(c.policy)),
                          child: Text(context.tr('管理订阅')),
                        ),
                        if (privacy != null)
                          TextButton(
                            onPressed: () => _open(privacy),
                            child: Text(context.tr('隐私政策')),
                          ),
                        if (terms != null)
                          TextButton(
                            onPressed: () => _open(terms),
                            child: Text(context.tr('使用条款')),
                          ),
                      ],
                    ),
                    if (_linkError) Text(context.tr('无法打开链接，请稍后重试。')),
                  ],
                ),
              ),
            ),
          ),
        ),
      );
    },
  );
}
