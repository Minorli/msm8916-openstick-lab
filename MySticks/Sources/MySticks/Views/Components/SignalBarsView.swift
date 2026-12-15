import SwiftUI

struct SignalBarsView: View {
    let bars: Int

    var body: some View {
        HStack(alignment: .bottom, spacing: 3) {
            ForEach(1...4, id: \.self) { idx in
                RoundedRectangle(cornerRadius: 1.5)
                    .fill(idx <= bars ? Color.green : Color.primary.opacity(0.14))
                    .frame(width: 4, height: CGFloat(5 + idx * 4))
            }
        }
    }
}
