import SwiftUI

/// Money has no fill percentage. Each account gets its own clear area in the illustration,
/// with the unit, estimated-cost labels and missing values supplied by the provider.
extension ThemeFace {
    @ViewBuilder func balance(_ report: RelayReport) -> some View {
        let title = report.balanceTitle
        let money = report.money(report.balance)
        let account = store.fresh ? report.choice.title : "非实时余额"
        switch skin {
        case .mecha, .eva, .sakura, .lavender:
            let x: CGFloat = skin == .lavender ? 130 : skin == .mecha ? 126 : 46
            let width: CGFloat = skin == .mecha ? 87 : 75
            let tint = skin == .eva ? Color(rgb: 0xff8b43) : accent
            if skin == .sakura {
                springSky
            }
            veil(from: 107, to: 140)
            label(title, small + 1, tint, x: x, y: 45, width: width)
            amount(money, x: x, y: 69, width: width, size: 24)
            accountName(account, x: x, y: 94, width: width)
            costs(report, y: 151)
        case .bujin, .huolin:
            veil(from: 62, to: 103)
            label(title + "  ·  " + account, small, accent, x: 88, y: 95, width: 151)
                .truncationMode(.middle)
            amount(money, x: 88, y: 119, width: 152, size: 28)
            costs(report, y: 152)
        case .mint:
            label(title, small, ink, x: 120, y: 26, width: 68, align: .trailing)
            amount(money, x: 88, y: 48, width: 134, size: 25)
            accountName(account, x: 88, y: 66, width: 133)
            costs(report, y: 90)
        default: EmptyView()
        }
    }

    private func accountName(_ title: String, x: CGFloat, y: CGFloat, width: CGFloat) -> some View {
        label(title, small, ink, x: x, y: y, width: width, weight: .semibold)
            .truncationMode(.middle)
    }

    private func amount(_ value: String, x: CGFloat, y: CGFloat, width: CGFloat, size: CGFloat) -> some View {
        Text(value).font(.system(size: size, weight: .heavy, design: skin == .lavender ? .serif : .rounded))
            .tracking(-0.5)
            .minimumScaleFactor(0.35)
            .frame(width: width).position(x: x, y: y)
    }

    private func costs(_ report: RelayReport, y: CGFloat) -> some View {
        let width: CGFloat = skin == .mint ? 138 : 157
        return HStack(spacing: 0) {
            cost(report.todayTitle, value: report.money(report.todayCost))
            Rectangle().fill(ink.opacity(0.32)).frame(width: 1, height: 22)
            cost(report.yesterdayTitle, value: report.money(report.yesterdayCost))
        }.frame(width: width).position(x: 88, y: y)
    }

    private func cost(_ title: String, value: String) -> some View {
        VStack(spacing: 0) {
            Text(title).font(.system(size: small - 1, weight: .semibold))
            Text(value).font(.system(size: 14, weight: .heavy, design: .rounded))
                .foregroundStyle(accent).minimumScaleFactor(0.46)
        }
        .frame(maxWidth: .infinity)
    }
}
