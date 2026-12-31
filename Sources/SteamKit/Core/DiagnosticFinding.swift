//
//  DiagnosticFinding.swift
//  SteamKit
//
//  Shared diagnostic finding model used by analysis modules
//  (pipe flow, turbine cylinder, desuperheater / PRDS, …).
//

import Foundation

/// 诊断结论严重程度：正常 < 注意 < 严重。
public enum DiagnosticSeverity: String, CaseIterable, Identifiable, Codable, Sendable, Comparable {
    case normal
    case warning
    case critical

    public var id: Self { self }

    public var name: String {
        switch self {
        case .normal: "正常"
        case .warning: "注意"
        case .critical: "严重"
        }
    }

    private var rank: Int {
        switch self {
        case .normal: 0
        case .warning: 1
        case .critical: 2
        }
    }

    public static func < (lhs: Self, rhs: Self) -> Bool { lhs.rank < rhs.rank }
}

/// 单条诊断结论。`id` 为稳定的机器可读代码（如 `EFFICIENCY_OVER_100`），UI 可据此做图标/排序。
public struct DiagnosticFinding: Identifiable, Codable, Sendable, Equatable, Hashable {
    /// 稳定代码，例如 `VELOCITY_HIGH`、`EFFICIENCY_OVER_100`。
    public let id: String
    public let severity: DiagnosticSeverity
    /// 简明中文工程标题。
    public let title: String
    /// 引用实际计算数值的可执行说明。
    public let detail: String
    /// 可选排查提示（可能原因）。
    public let likelyCause: String?

    /// `id` 的别名，保留给早期调用方（管道流速模块与界面）。
    public var code: String { id }

    public init(
        id: String,
        severity: DiagnosticSeverity,
        title: String,
        detail: String,
        likelyCause: String? = nil
    ) {
        self.id = id
        self.severity = severity
        self.title = title
        self.detail = detail
        self.likelyCause = likelyCause
    }

    public init(
        code: String,
        severity: DiagnosticSeverity,
        title: String,
        detail: String,
        likelyCause: String? = nil
    ) {
        self.init(id: code, severity: severity, title: title, detail: detail, likelyCause: likelyCause)
    }
}

extension Array where Element == DiagnosticFinding {
    /// 最高严重程度；空数组视为正常。
    public var overallSeverity: DiagnosticSeverity {
        map(\.severity).max() ?? .normal
    }

    /// `overallSeverity` 的别名（早期调用方使用）。
    public var worstSeverity: DiagnosticSeverity { overallSeverity }
}
