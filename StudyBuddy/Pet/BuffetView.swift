import SwiftUI

struct BuffetView: View {
  let dishes: [BuffetDish]
  let time: Double
  let name: String
  var body: some View {
    GeometryReader { geo in
      let w = geo.size.width
      let h = geo.size.height
      ZStack(alignment: .topLeading) {
        ForEach([0.09, 0.89], id: \.self) { x in
          Capsule().fill(.brown).frame(width: 4, height: h * 0.45).position(x: w * x, y: h * 0.76)
        }
        RoundedRectangle(cornerRadius: 3).fill(Color(red: 0.53, green: 0.23, blue: 0.23))
          .frame(width: w, height: h * 0.20).position(x: w / 2, y: h * 0.60)
        Capsule().fill(Color(red: 1, green: 0.88, blue: 0.65)).frame(width: w, height: 5).position(
          x: w / 2, y: h * 0.51)
        ForEach(dishes.indices, id: \.self) { i in
          let x = (Double(i) + 0.5) * w / Double(dishes.count)
          Ellipse().fill(.white).shadow(radius: 1).frame(
            width: w / Double(dishes.count) * 0.86, height: 6
          ).position(x: x, y: h * 0.49)
          Text(dishes[i].symbol).font(.system(size: min(23, w / Double(dishes.count) * 0.78)))
            .position(x: x, y: h * 0.33)
          if dishes[i].symbol == "🍲" {
            let steam = time.truncatingRemainder(dividingBy: 2) / 2
            Text("∿").foregroundStyle(.white).opacity(1 - steam).rotationEffect(.degrees(-75))
              .position(x: x + 2 * sin(steam * 5), y: h * 0.12 - 5 * steam)
          }
        }
      }
    }.accessibilityLabel(name + "自助桌")
  }
}
