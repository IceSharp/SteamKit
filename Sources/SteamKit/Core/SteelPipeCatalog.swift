//
//  SteelPipeCatalog.swift
//  SteamKit
//
//  Reference catalog of metric seamless steel pipe sizes commonly seen in power plants.
//

import Foundation

/// 公制无缝钢管规格（外径 × 壁厚，单位 mm）。
public struct SteelPipeSpec: Identifiable, Codable, Sendable, Equatable, Hashable {
    /// 外径 OD (mm)
    public let outerDiameterMM: Double
    /// 壁厚 δ (mm)
    public let wallThicknessMM: Double
    /// 常用场合分类，如 "常用蒸汽/水"
    public let note: String?

    public init(outerDiameterMM: Double, wallThicknessMM: Double, note: String? = nil) {
        self.outerDiameterMM = outerDiameterMM
        self.wallThicknessMM = wallThicknessMM
        self.note = note
    }

    /// 内径 dᵢ = OD − 2δ (mm)
    public var innerDiameterMM: Double { outerDiameterMM - 2 * wallThicknessMM }

    /// 流通截面积 (m²)
    public var flowAreaM2: Double {
        let d = innerDiameterMM / 1000
        return Double.pi * d * d / 4
    }

    /// 图纸标注，如 "Φ219×6"、"Φ25×2.5"
    public var label: String {
        "Φ" + String(format: "%g", outerDiameterMM) + "×" + String(format: "%g", wallThicknessMM)
    }

    public var id: String { label }

    /// 作为 `PipeFlowAnalyzer` 的几何输入。
    public var geometry: PipeGeometryInput {
        .outerDiameterAndWall(outerDiameterMM: outerDiameterMM, wallThicknessMM: wallThicknessMM)
    }
}

extension SteelPipeSpec {
    private static let drain = "疏放水/仪表取样"
    private static let branch = "疏水/减温水/小支管"
    private static let common = "常用蒸汽/水"
    private static let header = "抽汽/给水/供热母管"
    private static let large = "大口径母管/风道"

    /// 电厂常用公制无缝钢管典型规格（按外径、壁厚升序）。
    ///
    /// 这是便于初选的**典型名义尺寸参考表**，并非某一强制标准的完整规格表；实际选型壁厚须按设计压力、
    /// 温度、材质及 GB/T 5310、GB/T 8163、DL/T 5054 等适用规范校核。可在此直接增补或替换条目，
    /// 或向 `nearestSizes(forInnerDiameterMM:in:)` 传入自定义目录。
    public static let commonPowerPlantCatalog: [SteelPipeSpec] = [
        .init(outerDiameterMM: 25, wallThicknessMM: 2.5, note: drain),
        .init(outerDiameterMM: 32, wallThicknessMM: 3, note: drain),
        .init(outerDiameterMM: 45, wallThicknessMM: 3.5, note: branch),
        .init(outerDiameterMM: 57, wallThicknessMM: 3.5, note: branch),
        .init(outerDiameterMM: 76, wallThicknessMM: 4, note: branch),
        .init(outerDiameterMM: 89, wallThicknessMM: 4, note: branch),
        .init(outerDiameterMM: 108, wallThicknessMM: 4, note: common),
        .init(outerDiameterMM: 133, wallThicknessMM: 4.5, note: common),
        .init(outerDiameterMM: 159, wallThicknessMM: 4.5, note: common),
        .init(outerDiameterMM: 159, wallThicknessMM: 6, note: common),
        .init(outerDiameterMM: 219, wallThicknessMM: 6, note: common),
        .init(outerDiameterMM: 219, wallThicknessMM: 8, note: common),
        .init(outerDiameterMM: 273, wallThicknessMM: 7, note: header),
        .init(outerDiameterMM: 273, wallThicknessMM: 9, note: header),
        .init(outerDiameterMM: 325, wallThicknessMM: 8, note: header),
        .init(outerDiameterMM: 325, wallThicknessMM: 10, note: header),
        .init(outerDiameterMM: 377, wallThicknessMM: 9, note: header),
        .init(outerDiameterMM: 377, wallThicknessMM: 11, note: header),
        .init(outerDiameterMM: 426, wallThicknessMM: 10, note: header),
        .init(outerDiameterMM: 426, wallThicknessMM: 12, note: header),
        .init(outerDiameterMM: 480, wallThicknessMM: 10, note: large),
        .init(outerDiameterMM: 529, wallThicknessMM: 10, note: large),
        .init(outerDiameterMM: 529, wallThicknessMM: 12, note: large),
        .init(outerDiameterMM: 630, wallThicknessMM: 12, note: large),
    ]

    /// 计算内径两侧相邻的外径档规格。
    ///
    /// - `smaller`：内径 < 目标值的规格中外径最大的一档（流速将高于目标）；
    /// - `larger`：内径 ≥ 目标值的规格中外径最小的一档（流速不超过目标）。
    ///
    /// 同一外径档内取满足条件的最大内径（即目录中最薄的壁厚），因为壁厚由设计压力/温度/材质决定，
    /// 不应因"内径更接近"而偏向厚壁规格；实际壁厚须另行强度校核。目标值无效时返回 (nil, nil)。
    public static func nearestSizes(
        forInnerDiameterMM targetID: Double,
        in catalog: [SteelPipeSpec] = commonPowerPlantCatalog
    ) -> (smaller: SteelPipeSpec?, larger: SteelPipeSpec?) {
        guard targetID.isFinite, targetID > 0 else { return (nil, nil) }
        let valid = catalog.filter { $0.innerDiameterMM > 0 }
        let below = valid.filter { $0.innerDiameterMM < targetID }
        let above = valid.filter { $0.innerDiameterMM >= targetID }
        let smaller = below.map(\.outerDiameterMM).max().flatMap { od in
            below.filter { $0.outerDiameterMM == od }.max { $0.innerDiameterMM < $1.innerDiameterMM }
        }
        let larger = above.map(\.outerDiameterMM).min().flatMap { od in
            above.filter { $0.outerDiameterMM == od }.max { $0.innerDiameterMM < $1.innerDiameterMM }
        }
        return (smaller, larger)
    }
}
