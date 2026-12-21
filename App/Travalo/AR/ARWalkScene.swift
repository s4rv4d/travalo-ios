import RealityKit
import UIKit

/// The 3D pieces of AR walking guidance: floating chevrons, the destination pin, the ground path.
/// Sizes are in metres. A chevron points along its local -z.
@MainActor
enum ARWalkScene {
    static let accent = UIColor(red: 0x2F / 255, green: 0x6F / 255, blue: 0xED / 255, alpha: 1)
    static let accentLight = UIColor(red: 0x7F / 255, green: 0xB2 / 255, blue: 1, alpha: 1)
    static let green = UIColor(red: 0x4A / 255, green: 0xDE / 255, blue: 0x80 / 255, alpha: 1)
    static let page = UIColor(red: 0x11 / 255, green: 0x14 / 255, blue: 0x1B / 255, alpha: 1)

    /// Height of the chevrons above the ground: a little under eye level.
    static let chevronHeight: Float = 1.25
    /// Tilt of a chevron, tip up, so its face shows from behind at eye level.
    static let chevronTilt: Float = 0.9

    /// A ">"-shaped arrow lying almost flat, tip forward. Turns are drawn lighter.
    static func chevron(turn: Bool) -> Entity {
        let root = Entity()
        let tilted = Entity()
        tilted.orientation = simd_quatf(angle: chevronTilt, axis: [1, 0, 0])
        let material = UnlitMaterial(color: turn ? accentLight : accent)
        let arm = MeshResource.generateBox(width: 0.12, height: 0.04, depth: 0.5, cornerRadius: 0.02)
        for side: Float in [-1, 1] {
            let piece = ModelEntity(mesh: arm, materials: [material])
            piece.position = [side * 0.13, 0, -0.02]
            piece.orientation = simd_quatf(angle: side * 0.62, axis: [0, 1, 0])
            tilted.addChild(piece)
        }
        root.addChild(tilted)
        return root
    }

    /// A pole with a round head and the place's name on a label that always faces the camera.
    /// Its origin is at the foot of the pole (on the ground).
    static func pin(name: String) -> Entity {
        let root = Entity()
        let pole = ModelEntity(mesh: .generateCylinder(height: 2.4, radius: 0.04), materials: [UnlitMaterial(color: .white)])
        pole.position = [0, 1.2, 0]
        root.addChild(pole)
        let head = ModelEntity(mesh: .generateSphere(radius: 0.3), materials: [UnlitMaterial(color: green)])
        head.position = [0, 2.6, 0]
        root.addChild(head)

        let label = Entity()
        label.position = [0, 3.25, 0]
        label.components.set(BillboardComponent())
        let text = MeshResource.generateText(
            String(name.prefix(40)), extrusionDepth: 0.005, font: .systemFont(ofSize: 0.26, weight: .semibold),
            containerFrame: .zero, alignment: .center, lineBreakMode: .byTruncatingTail)
        let bounds = text.bounds
        let textEntity = ModelEntity(mesh: text, materials: [UnlitMaterial(color: .white)])
        textEntity.position = [-bounds.center.x, -bounds.center.y, 0.01]
        var plateMaterial = UnlitMaterial(color: page)
        plateMaterial.blending = .transparent(opacity: .init(floatLiteral: 0.85))
        let plate = ModelEntity(
            mesh: .generatePlane(width: bounds.extents.x + 0.24, height: bounds.extents.y + 0.16, cornerRadius: 0.08),
            materials: [plateMaterial])
        label.addChild(plate)
        label.addChild(textEntity)
        root.addChild(label)
        return root
    }

    /// One piece of the path on the ground: 1 m long along -z, scaled along z to fit.
    static func pathSegment() -> ModelEntity {
        var material = UnlitMaterial(color: accent)
        material.blending = .transparent(opacity: .init(floatLiteral: 0.5))
        return ModelEntity(mesh: .generateBox(width: 0.35, height: 0.015, depth: 1), materials: [material])
    }
}
