import SwiftUI

#if canImport(UIKit)
import UIKit
typealias PetArtwork = UIImage
extension Image {
  init(petArtwork: PetArtwork) { self.init(uiImage: petArtwork) }
}
#else
import AppKit
typealias PetArtwork = NSImage
extension Image {
  init(petArtwork: PetArtwork) { self.init(nsImage: petArtwork) }
}
#endif

enum Exercise: String, Codable {
  case fly, bench, curl, press, lateral, row, squat, triceps
}

enum WashAction: String, Codable, CaseIterable {
  case brush, washFace, shower
}

enum ClothingStyle: String, Codable { case knit, sailor, overalls, varsity, aloha, duffle, breton, apron, perfecto, western }

struct WeekdayOutfit: Codable {
  var weekday: Int
  var name: String
  var style: ClothingStyle
  var fabric, trim: String
}

enum GymCut: String, Codable { case track, jersey, singlet }

struct GymKit: Codable {
  var cut: GymCut
  var name, fabric, trim: String
}

struct OutfitPin: Codable {
  var symbol, color: String
}

struct Juice: Codable, Equatable {
  var name, symbol, color: String
}

struct BuffetDish: Codable { var name, symbol, reaction: String }
