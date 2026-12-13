import SwiftUI

struct SpeechBubbleView: View {
  let text: String
  let style: Config.Appearance
  var body: some View {
    Text(text).font(.system(.callout, design: .rounded, weight: .medium))
      .foregroundStyle(.primary).multilineTextAlignment(.center)
      .padding(.horizontal, style.bubbleInsetX).padding(.vertical, style.bubbleInsetY)
      .background(.regularMaterial, in: RoundedRectangle(cornerRadius: style.bubbleRadius))
      .shadow(
        color: .black.opacity(style.bubbleShadowOpacity), radius: style.bubbleShadowRadius,
        y: style.bubbleShadowY)
  }
}
