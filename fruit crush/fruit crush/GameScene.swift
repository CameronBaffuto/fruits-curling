//
//  GameScene.swift
//  fruit crush
//
//  Created by Cameron Baffuto on 2/22/26.
//

import SpriteKit
import UIKit
import AudioToolbox

final class GameScene: SKScene, SKPhysicsContactDelegate {

    private enum PhysicsCategory {
        static let dot: UInt32 = 0x1 << 0
        static let wall: UInt32 = 0x1 << 1
    }

    private enum Layout {
        static let tierPhysicsRadii: [CGFloat] = [14, 16, 18, 20, 22, 24]
        static let tierEmojiSizes: [CGFloat] = [30, 36, 42, 48, 54, 60]
        static let currentPreviewRadius: CGFloat = 18
        static let nextPreviewRadius: CGFloat = 14
        static let launcherRingRadius: CGFloat = 34
        static let launchSpawnGap: CGFloat = 6
        static let laneDotSideInset: CGFloat = 28
        static let maxDotRadius: CGFloat = 24
    }

    private enum RoundState {
        case playing
        case won
        case lost
    }

    private struct DotSpec: Equatable {
        let colorIndex: Int
        let tier: Int
    }

    private let palette: [SKColor] = [
        SKColor(red: 0.34, green: 0.82, blue: 0.45, alpha: 1.0), // Green
        SKColor(red: 0.98, green: 0.77, blue: 0.23, alpha: 1.0), // Yellow
        SKColor(red: 0.98, green: 0.35, blue: 0.43, alpha: 1.0), // Red
        SKColor(red: 0.29, green: 0.57, blue: 0.95, alpha: 1.0)  // Blue
    ]

    private let emojiProgressions: [[String]] = [
        ["🍏", "🫛", "🫑", "🥒", "🥑", "🥦"], // Green
        ["🍋", "🌽", "🍌", "🌻", "🧅", "🍍"], // Yellow
        ["🍓", "🍒", "🍎", "🦞", "🌶️", "🍅"], // Red
        ["🫐", "🍇", "🐟", "🍆", "🪻", "🍠"]  // Blue
    ]

    private var maxTier: Int {
        (emojiProgressions.first?.count ?? 1) - 1
    }
    private let loseLineTolerance: CGFloat = 8
    private let gardenGrassColor = SKColor(red: 0.72, green: 0.86, blue: 0.63, alpha: 1.0)

    private var didBuildScene = false
    private var safeFrame = CGRect.zero
    private var laneFrame = CGRect.zero
    private var launcherAnchor = CGPoint.zero
    private var launchLineY: CGFloat = 0

    private var isAiming = false
    private let aimLine = SKShapeNode()
    private let overlayNode = SKNode()

    private let scoreLabel = SKLabelNode(fontNamed: "AvenirNext-Bold")
    private let scoreBadge = SKShapeNode(rectOf: CGSize(width: 138, height: 40), cornerRadius: 14)
    private let scoreTitleLabel = SKLabelNode(fontNamed: "AvenirNext-Heavy")
    private let nextLabel = SKLabelNode(fontNamed: "AvenirNext-DemiBold")
    private let currentPreview = SKShapeNode(circleOfRadius: Layout.currentPreviewRadius)
    private let nextPreview = SKShapeNode(circleOfRadius: Layout.nextPreviewRadius)
    private let completionRow = SKNode()
    private let restartButton = SKShapeNode(rectOf: CGSize(width: 122, height: 34), cornerRadius: 11)
    private let restartLabel = SKLabelNode(fontNamed: "AvenirNext-DemiBold")

    private var score = 0 {
        didSet {
            scoreLabel.text = "\(score)"
            animateScoreBadge()
            updateHudLayout()
        }
    }

    private var roundState: RoundState = .playing
    private var currentSpec = DotSpec(colorIndex: 0, tier: 0)
    private var nextSpec = DotSpec(colorIndex: 1, tier: 0)
    private var dotID = 0
    private var mergeLocks = Set<String>()
    private var completedColors = Set<Int>()
    private var completionSlotLabels: [SKLabelNode] = []
    private var launchSoundName: String?
    private var mergeSoundName: String?

    private let launchImpact = UIImpactFeedbackGenerator(style: .light)
    private let mergeImpact = UIImpactFeedbackGenerator(style: .medium)
    private let finishFeedback = UINotificationFeedbackGenerator()

    override func didMove(to view: SKView) {
        resolveSoundAssets()
        buildScene()
        DispatchQueue.main.async { [weak self] in
            self?.buildScene()
        }
    }

    override func didChangeSize(_ oldSize: CGSize) {
        if didBuildScene {
            buildScene()
        }
    }

    override func update(_ currentTime: TimeInterval) {
        cleanupOffscreenDots()

        guard roundState == .playing else { return }
        evaluateRoundState()
    }

    override func touchesBegan(_ touches: Set<UITouch>, with event: UIEvent?) {
        guard let touch = touches.first else { return }
        let point = touch.location(in: self)

        if restartButton.contains(point) {
            buildScene()
            return
        }

        if roundState != .playing {
            buildScene()
            return
        }

        let distance = hypot(point.x - launcherAnchor.x, point.y - launcherAnchor.y)
        if distance <= 170 || point.y < (launchLineY + 24) {
            isAiming = true
            updateAimLine(to: point)
        }
    }

    override func touchesMoved(_ touches: Set<UITouch>, with event: UIEvent?) {
        guard roundState == .playing, isAiming, let touch = touches.first else { return }
        updateAimLine(to: touch.location(in: self))
    }

    override func touchesCancelled(_ touches: Set<UITouch>, with event: UIEvent?) {
        cancelAiming()
    }

    override func touchesEnded(_ touches: Set<UITouch>, with event: UIEvent?) {
        guard roundState == .playing, isAiming, let touch = touches.first else { return }
        let point = touch.location(in: self)
        cancelAiming()
        launchDot(towards: point)
    }

    func didBegin(_ contact: SKPhysicsContact) {
        guard roundState == .playing else { return }
        guard
            let nodeA = contact.bodyA.node as? SKShapeNode,
            let nodeB = contact.bodyB.node as? SKShapeNode,
            let specA = spec(for: nodeA),
            let specB = spec(for: nodeB)
        else {
            return
        }

        guard specA == specB else { return }
        guard !isMerging(nodeA), !isMerging(nodeB) else { return }

        let idA = dotIdentifier(for: nodeA)
        let idB = dotIdentifier(for: nodeB)
        let mergeKey = pairKey(idA, idB)
        guard !mergeLocks.contains(mergeKey) else { return }

        mergeLocks.insert(mergeKey)
        setMerging(true, on: nodeA)
        setMerging(true, on: nodeB)
        nodeA.physicsBody?.categoryBitMask = 0
        nodeA.physicsBody?.collisionBitMask = 0
        nodeB.physicsBody?.categoryBitMask = 0
        nodeB.physicsBody?.collisionBitMask = 0

        let mergePosition = CGPoint(
            x: (nodeA.position.x + nodeB.position.x) * 0.5,
            y: (nodeA.position.y + nodeB.position.y) * 0.5
        )

        let velocityA = nodeA.physicsBody?.velocity ?? .zero
        let velocityB = nodeB.physicsBody?.velocity ?? .zero
        let mergedVelocity = CGVector(
            dx: (velocityA.dx + velocityB.dx) * 0.4,
            dy: (velocityA.dy + velocityB.dy) * 0.4
        )

        spawnMergeVFX(at: mergePosition, color: palette[specA.colorIndex], tier: specA.tier)
        playMergeSFX()

        let collapse = SKAction.group([
            SKAction.scale(to: 0.1, duration: 0.08),
            SKAction.fadeOut(withDuration: 0.08)
        ])
        nodeA.run(collapse)
        nodeB.run(collapse)

        run(SKAction.sequence([
            SKAction.wait(forDuration: 0.08),
            SKAction.run { [weak self, weak nodeA, weak nodeB] in
                guard let self else { return }
                nodeA?.removeFromParent()
                nodeB?.removeFromParent()

                if specA.tier < self.maxTier {
                    let upgraded = DotSpec(colorIndex: specA.colorIndex, tier: specA.tier + 1)
                    let mergedNode = self.makeDot(spec: upgraded)
                    mergedNode.position = mergePosition
                    mergedNode.setScale(0.75)
                    self.addChild(mergedNode)
                    mergedNode.run(SKAction.scale(to: 1.0, duration: 0.08))
                    mergedNode.physicsBody?.velocity = mergedVelocity
                    self.score += self.scoreForMerge(tier: specA.tier, completedChain: false)
                } else {
                    self.score += self.scoreForMerge(tier: specA.tier, completedChain: true)
                    self.markColorCompleted(specA.colorIndex, from: mergePosition)
                }

                self.mergeLocks.remove(mergeKey)
                self.evaluateRoundState()
            }
        ]))
    }

    private func buildScene() {
        removeAllChildren()
        removeAllActions()
        mergeLocks.removeAll()

        didBuildScene = true
        isAiming = false
        dotID = 0
        roundState = .playing
        completedColors.removeAll()
        completionSlotLabels.removeAll()

        safeFrame = safePlayableFrame()
        backgroundColor = gardenGrassColor

        physicsWorld.gravity = .zero
        physicsWorld.contactDelegate = self

        score = 0
        currentSpec = randomSpec()
        nextSpec = randomSpec()

        buildLane()
        buildGardenBackdrop()
        buildHud()
        buildCompletionRow()
        spawnStarterDots(count: 0)
        refreshPreviews()
        addChild(overlayNode)
        overlayNode.removeAllChildren()

        launchImpact.prepare()
        mergeImpact.prepare()
        finishFeedback.prepare()
    }

    private func buildLane() {
        let horizontalInset = safeFrame.width * 0.09
        let verticalInset: CGFloat = 14
        let hudReserve: CGFloat = 106
        laneFrame = CGRect(
            x: safeFrame.minX + horizontalInset,
            y: safeFrame.minY + verticalInset,
            width: safeFrame.width - (horizontalInset * 2),
            height: safeFrame.height - verticalInset - hudReserve
        )

        let laneNode = SKShapeNode(rect: laneFrame, cornerRadius: 18)
        laneNode.fillColor = SKColor(red: 0.73, green: 0.51, blue: 0.30, alpha: 1.0)
        laneNode.strokeColor = SKColor(red: 0.49, green: 0.31, blue: 0.16, alpha: 1.0)
        laneNode.lineWidth = 4
        laneNode.zPosition = -20
        addChild(laneNode)

        let plankCount = 6
        for index in 1..<plankCount {
            let x = laneFrame.minX + (laneFrame.width / CGFloat(plankCount)) * CGFloat(index)
            let plank = SKShapeNode(rectOf: CGSize(width: 2, height: laneFrame.height - 20))
            plank.fillColor = SKColor(red: 0.67, green: 0.46, blue: 0.25, alpha: 0.6)
            plank.strokeColor = .clear
            plank.position = CGPoint(x: x, y: laneFrame.midY)
            plank.zPosition = -19
            addChild(plank)
        }

        launchLineY = laneFrame.minY + laneFrame.height * 0.18
        let markerCount = 16
        let markerWidth = laneFrame.width / CGFloat(markerCount * 2)
        for index in 0..<markerCount {
            let marker = SKShapeNode(rectOf: CGSize(width: markerWidth, height: 4), cornerRadius: 2)
            marker.fillColor = .white
            marker.strokeColor = .clear
            marker.alpha = 0.85
            marker.position = CGPoint(
                x: laneFrame.minX + markerWidth + CGFloat(index) * markerWidth * 2,
                y: launchLineY
            )
            marker.zPosition = -10
            addChild(marker)
        }

        launcherAnchor = CGPoint(x: laneFrame.midX, y: laneFrame.minY + 28)

        let launcherRing = SKShapeNode(circleOfRadius: Layout.launcherRingRadius)
        launcherRing.position = launcherAnchor
        launcherRing.fillColor = SKColor(red: 0.19, green: 0.22, blue: 0.28, alpha: 1.0)
        launcherRing.strokeColor = SKColor(red: 0.91, green: 0.82, blue: 0.63, alpha: 1.0)
        launcherRing.lineWidth = 3
        launcherRing.zPosition = 5
        addChild(launcherRing)

        let wallNode = SKNode()
        wallNode.physicsBody = SKPhysicsBody(edgeLoopFrom: laneFrame.insetBy(dx: 10, dy: 10))
        wallNode.physicsBody?.categoryBitMask = PhysicsCategory.wall
        wallNode.physicsBody?.collisionBitMask = PhysicsCategory.dot
        wallNode.physicsBody?.friction = 0.25
        addChild(wallNode)

        aimLine.strokeColor = .white
        aimLine.lineWidth = 3
        aimLine.lineCap = .round
        aimLine.alpha = 0.0
        aimLine.zPosition = 30
        addChild(aimLine)
    }

    private func buildGardenBackdrop() {
        let grass = SKShapeNode(rect: safeFrame)
        grass.fillColor = gardenGrassColor
        grass.strokeColor = .clear
        grass.zPosition = -80
        addChild(grass)

        let topHedge = SKShapeNode(rectOf: CGSize(width: laneFrame.width + 46, height: 44), cornerRadius: 22)
        topHedge.position = CGPoint(x: laneFrame.midX, y: laneFrame.maxY + 24)
        topHedge.fillColor = SKColor(red: 0.33, green: 0.61, blue: 0.30, alpha: 1.0)
        topHedge.strokeColor = SKColor(red: 0.25, green: 0.46, blue: 0.22, alpha: 1.0)
        topHedge.lineWidth = 2
        topHedge.zPosition = -65
        addChild(topHedge)

        let sideCount = 7
        let yStep = laneFrame.height / CGFloat(sideCount + 1)
        for index in 0..<sideCount {
            let y = laneFrame.minY + yStep * CGFloat(index + 1)
            let radius = CGFloat(17 + (index % 3) * 4)
            let xInset = CGFloat((index % 2) * 4)

            let leftBush = SKShapeNode(circleOfRadius: radius)
            leftBush.fillColor = SKColor(red: 0.37, green: 0.66, blue: 0.34, alpha: 1.0)
            leftBush.strokeColor = SKColor(red: 0.24, green: 0.50, blue: 0.23, alpha: 1.0)
            leftBush.lineWidth = 1.5
            leftBush.position = CGPoint(x: laneFrame.minX - radius - 6 - xInset, y: y)
            leftBush.zPosition = -63
            addChild(leftBush)

            let rightBush = SKShapeNode(circleOfRadius: radius)
            rightBush.fillColor = SKColor(red: 0.37, green: 0.66, blue: 0.34, alpha: 1.0)
            rightBush.strokeColor = SKColor(red: 0.24, green: 0.50, blue: 0.23, alpha: 1.0)
            rightBush.lineWidth = 1.5
            rightBush.position = CGPoint(x: laneFrame.maxX + radius + 6 + xInset, y: y)
            rightBush.zPosition = -63
            addChild(rightBush)
        }

        addFlower(at: CGPoint(x: laneFrame.minX - 26, y: laneFrame.minY + 88), petal: SKColor(red: 1.0, green: 0.61, blue: 0.67, alpha: 1.0))
        addFlower(at: CGPoint(x: laneFrame.maxX + 24, y: laneFrame.minY + 138), petal: SKColor(red: 1.0, green: 0.84, blue: 0.42, alpha: 1.0))
        addFlower(at: CGPoint(x: laneFrame.minX - 21, y: laneFrame.maxY - 92), petal: SKColor(red: 0.66, green: 0.82, blue: 1.0, alpha: 1.0))
        addFlower(at: CGPoint(x: laneFrame.maxX + 30, y: laneFrame.maxY - 140), petal: SKColor(red: 1.0, green: 0.72, blue: 0.48, alpha: 1.0))
    }

    private func addFlower(at point: CGPoint, petal: SKColor) {
        let stem = SKShapeNode(rectOf: CGSize(width: 3, height: 24), cornerRadius: 1.5)
        stem.position = CGPoint(x: point.x, y: point.y - 8)
        stem.fillColor = SKColor(red: 0.24, green: 0.58, blue: 0.25, alpha: 1.0)
        stem.strokeColor = .clear
        stem.zPosition = -62
        addChild(stem)

        let flower = SKNode()
        flower.position = point
        flower.zPosition = -61
        addChild(flower)

        let petalRadius: CGFloat = 6.5
        let orbit: CGFloat = 7
        for idx in 0..<5 {
            let angle = (CGFloat(idx) / 5) * .pi * 2
            let petalNode = SKShapeNode(circleOfRadius: petalRadius)
            petalNode.fillColor = petal
            petalNode.strokeColor = petal.withAlphaComponent(0.7)
            petalNode.lineWidth = 0.8
            petalNode.position = CGPoint(x: cos(angle) * orbit, y: sin(angle) * orbit)
            flower.addChild(petalNode)
        }

        let center = SKShapeNode(circleOfRadius: 4.5)
        center.fillColor = SKColor(red: 1.0, green: 0.94, blue: 0.75, alpha: 1.0)
        center.strokeColor = SKColor(red: 0.95, green: 0.78, blue: 0.42, alpha: 1.0)
        center.lineWidth = 0.8
        flower.addChild(center)
    }

    private func buildHud() {
        let hudY = safeFrame.maxY - 28

        scoreBadge.fillColor = SKColor(red: 0.96, green: 0.93, blue: 0.76, alpha: 1.0)
        scoreBadge.strokeColor = SKColor(red: 0.47, green: 0.62, blue: 0.31, alpha: 1.0)
        scoreBadge.lineWidth = 2.5
        scoreBadge.position = CGPoint(x: laneFrame.minX + 74, y: hudY - 1)
        scoreBadge.zPosition = 50
        addChild(scoreBadge)

        if scoreBadge.childNode(withName: "scoreShadow") == nil {
            let shadow = SKShapeNode(rectOf: CGSize(width: 138, height: 40), cornerRadius: 14)
            shadow.name = "scoreShadow"
            shadow.fillColor = SKColor.black.withAlphaComponent(0.12)
            shadow.strokeColor = .clear
            shadow.position = CGPoint(x: 0, y: -2)
            shadow.zPosition = -1
            scoreBadge.addChild(shadow)
        }

        if scoreBadge.childNode(withName: "scoreStar") == nil {
            let star = SKLabelNode(fontNamed: "AvenirNext-Bold")
            star.name = "scoreStar"
            star.text = "★"
            star.fontSize = 12
            star.fontColor = SKColor(red: 0.92, green: 0.69, blue: 0.20, alpha: 1.0)
            star.position = CGPoint(x: -52, y: 9)
            star.verticalAlignmentMode = .center
            scoreBadge.addChild(star)
        }

        scoreTitleLabel.text = "SCORE"
        scoreTitleLabel.fontSize = 11
        scoreTitleLabel.fontColor = SKColor(red: 0.34, green: 0.49, blue: 0.24, alpha: 1.0)
        scoreTitleLabel.horizontalAlignmentMode = .center
        scoreTitleLabel.verticalAlignmentMode = .center
        scoreTitleLabel.position = CGPoint(x: 4, y: 9)
        scoreTitleLabel.zPosition = 1
        if scoreTitleLabel.parent == nil {
            scoreBadge.addChild(scoreTitleLabel)
        }

        scoreLabel.fontSize = 23
        scoreLabel.fontColor = SKColor(red: 0.16, green: 0.24, blue: 0.12, alpha: 1.0)
        scoreLabel.horizontalAlignmentMode = .center
        scoreLabel.verticalAlignmentMode = .center
        scoreLabel.position = CGPoint(x: 4, y: -8)
        scoreLabel.zPosition = 1
        if scoreLabel.parent == nil {
            scoreBadge.addChild(scoreLabel)
        }

        nextLabel.fontSize = 16
        nextLabel.fontColor = SKColor(red: 0.18, green: 0.20, blue: 0.24, alpha: 1.0)
        nextLabel.horizontalAlignmentMode = .right
        nextLabel.verticalAlignmentMode = .center
        nextLabel.text = "Next"
        nextLabel.position = CGPoint(x: laneFrame.maxX - 18, y: hudY)
        nextLabel.zPosition = 50
        addChild(nextLabel)

        restartButton.fillColor = SKColor(red: 0.91, green: 0.95, blue: 0.86, alpha: 1.0)
        restartButton.strokeColor = SKColor(red: 0.40, green: 0.59, blue: 0.32, alpha: 1.0)
        restartButton.lineWidth = 2.3
        restartButton.position = CGPoint(x: safeFrame.midX, y: hudY - 1)
        restartButton.zPosition = 50
        addChild(restartButton)

        if restartButton.childNode(withName: "buttonShadow") == nil {
            let shadow = SKShapeNode(rectOf: CGSize(width: 122, height: 34), cornerRadius: 11)
            shadow.name = "buttonShadow"
            shadow.fillColor = SKColor.black.withAlphaComponent(0.16)
            shadow.strokeColor = .clear
            shadow.position = CGPoint(x: 0, y: -2)
            shadow.zPosition = -1
            restartButton.addChild(shadow)
        }

        restartLabel.text = "Start Over"
        restartLabel.fontSize = 14.5
        restartLabel.fontColor = SKColor(red: 0.20, green: 0.32, blue: 0.16, alpha: 1.0)
        restartLabel.horizontalAlignmentMode = .center
        restartLabel.verticalAlignmentMode = .center
        restartLabel.position = CGPoint(x: 0, y: 0)
        restartLabel.zPosition = 1
        if restartLabel.parent == nil {
            restartButton.addChild(restartLabel)
        }

        currentPreview.position = launcherAnchor
        currentPreview.zPosition = 8
        addChild(currentPreview)

        nextPreview.position = CGPoint(x: laneFrame.maxX - 24, y: hudY - 24)
        nextPreview.zPosition = 51
        addChild(nextPreview)

        updateHudLayout()
    }

    private func buildCompletionRow() {
        completionRow.removeAllChildren()
        completionRow.zPosition = 52
        addChild(completionRow)

        let rowBackground = SKShapeNode(rectOf: CGSize(width: laneFrame.width - 24, height: 30), cornerRadius: 15)
        rowBackground.fillColor = SKColor(red: 0.86, green: 0.93, blue: 0.79, alpha: 0.95)
        rowBackground.strokeColor = SKColor(red: 0.47, green: 0.62, blue: 0.31, alpha: 0.45)
        rowBackground.lineWidth = 1.3
        rowBackground.position = CGPoint(x: laneFrame.midX, y: laneFrame.maxY + 20)
        completionRow.addChild(rowBackground)

        let slotCount = emojiProgressions.count
        let slotRadius: CGFloat = 12
        let spacing: CGFloat = 22
        let totalWidth = (CGFloat(slotCount) * slotRadius * 2) + (CGFloat(slotCount - 1) * spacing)
        let startX = laneFrame.midX - (totalWidth * 0.5) + slotRadius
        let y = laneFrame.maxY + 20

        for index in 0..<slotCount {
            let slot = SKShapeNode(circleOfRadius: slotRadius)
            slot.fillColor = SKColor(red: 0.90, green: 0.96, blue: 0.86, alpha: 1.0)
            slot.strokeColor = palette[index].withAlphaComponent(0.9)
            slot.lineWidth = 2
            slot.position = CGPoint(x: startX + CGFloat(index) * (slotRadius * 2 + spacing), y: y)
            completionRow.addChild(slot)

            let emojiLabel = SKLabelNode(fontNamed: "AppleColorEmoji")
            emojiLabel.text = emojiProgressions[index].last
            emojiLabel.fontSize = 17
            emojiLabel.alpha = 0.25
            emojiLabel.verticalAlignmentMode = .center
            emojiLabel.position = CGPoint(x: 0, y: -1)
            slot.addChild(emojiLabel)
            completionSlotLabels.append(emojiLabel)
        }
    }

    private func updateHudLayout() {
        guard restartButton.parent != nil else { return }

        let padding: CGFloat = 16
        let buttonHalfWidth = restartButton.frame.width * 0.5
        let minCenterX = scoreBadge.frame.maxX + padding + buttonHalfWidth
        let maxCenterX = nextLabel.frame.minX - padding - buttonHalfWidth

        if minCenterX > maxCenterX {
            restartButton.isHidden = true
            return
        }

        restartButton.isHidden = false
        restartButton.position.x = clamped(safeFrame.midX, min: minCenterX, max: maxCenterX)
    }

    private func animateScoreBadge() {
        guard scoreBadge.parent != nil else { return }
        scoreBadge.removeAction(forKey: "scorePop")
        let pop = SKAction.sequence([
            SKAction.scale(to: 1.06, duration: 0.08),
            SKAction.scale(to: 1.0, duration: 0.10)
        ])
        scoreBadge.run(pop, withKey: "scorePop")
    }

    private func markColorCompleted(_ colorIndex: Int, from worldPosition: CGPoint) {
        guard colorIndex >= 0, colorIndex < emojiProgressions.count else { return }
        guard !completedColors.contains(colorIndex) else { return }

        completedColors.insert(colorIndex)

        if colorIndex < completionSlotLabels.count {
            let slotLabel = completionSlotLabels[colorIndex]
            slotLabel.alpha = 1.0
            slotLabel.run(SKAction.sequence([
                SKAction.scale(to: 1.2, duration: 0.10),
                SKAction.scale(to: 1.0, duration: 0.10)
            ]))

            if let slotNode = slotLabel.parent {
                let target = completionRow.convert(slotNode.position, to: self)
                let flyer = SKLabelNode(fontNamed: "AppleColorEmoji")
                flyer.text = emojiProgressions[colorIndex].last
                flyer.fontSize = emojiFontSize(for: maxTier)
                flyer.position = worldPosition
                flyer.zPosition = 120
                addChild(flyer)
                flyer.run(SKAction.sequence([
                    SKAction.group([
                        SKAction.move(to: target, duration: 0.30),
                        SKAction.scale(to: 0.45, duration: 0.30),
                        SKAction.fadeOut(withDuration: 0.30)
                    ]),
                    SKAction.removeFromParent()
                ]))
            }
        }

        clearDots(ofColor: colorIndex)
        refillUpcomingQueue()
        refreshPreviews()
    }

    private func clearDots(ofColor colorIndex: Int) {
        for case let dot as SKShapeNode in children {
            guard dot.userData?["dotID"] != nil else { continue }
            guard (dot.userData?["colorIndex"] as? Int) == colorIndex else { continue }
            dot.removeFromParent()
        }
    }

    private func refillUpcomingQueue() {
        guard completedColors.count < emojiProgressions.count else { return }
        if completedColors.contains(currentSpec.colorIndex) {
            currentSpec = randomSpec()
        }
        if completedColors.contains(nextSpec.colorIndex) {
            nextSpec = randomSpec()
        }
    }

    private func spawnStarterDots(count: Int) {
        guard count > 0 else { return }

        for _ in 0..<count {
            let spec = DotSpec(colorIndex: Int.random(in: 0..<emojiProgressions.count), tier: Int.random(in: 0...1))
            let dot = makeDot(spec: spec)
            let radius = dotRadius(for: spec.tier)
            dot.position = CGPoint(
                x: CGFloat.random(in: (laneFrame.minX + radius + Layout.laneDotSideInset)...(laneFrame.maxX - radius - Layout.laneDotSideInset)),
                y: CGFloat.random(in: (laneFrame.minY + laneFrame.height * 0.52)...(laneFrame.maxY - 48))
            )
            addChild(dot)
            dot.physicsBody?.velocity = CGVector(
                dx: CGFloat.random(in: -20...20),
                dy: CGFloat.random(in: -20...20)
            )
        }
    }

    private func launchDot(towards point: CGPoint) {
        let clampedPoint = clampedAimPoint(for: point)
        let dx = clampedPoint.x - launcherAnchor.x
        let dy = clampedPoint.y - launcherAnchor.y
        guard dy > 35 else { return }

        let power = clamped((dy - 35) / 280, min: 0.2, max: 1.0)
        let velocity = CGVector(
            dx: clamped(dx * 3.6, min: -220, max: 220),
            dy: 430 + (410 * power)
        )

        let launchRadius = dotRadius(for: currentSpec.tier)
        let dot = makeDot(spec: currentSpec)
        dot.position = CGPoint(x: launcherAnchor.x, y: launcherAnchor.y + launchRadius + Layout.launchSpawnGap)
        addChild(dot)
        dot.physicsBody?.velocity = velocity

        spawnLaunchVFX(at: dot.position, color: palette[currentSpec.colorIndex])
        playLaunchSFX()

        currentSpec = nextSpec
        nextSpec = randomSpec()
        refillUpcomingQueue()
        refreshPreviews()
    }

    private func updateAimLine(to point: CGPoint) {
        let target = clampedAimPoint(for: point)

        let path = CGMutablePath()
        path.move(to: launcherAnchor)
        path.addLine(to: target)
        aimLine.path = path
        aimLine.alpha = 0.9
    }

    private func cancelAiming() {
        isAiming = false
        aimLine.alpha = 0.0
    }

    private func clampedAimPoint(for point: CGPoint) -> CGPoint {
        let x = clamped(point.x, min: laneFrame.minX + Layout.maxDotRadius + 4, max: laneFrame.maxX - Layout.maxDotRadius - 4)
        let y = clamped(point.y, min: launcherAnchor.y + dotRadius(for: 0) + 8, max: laneFrame.maxY - 40)
        return CGPoint(x: x, y: y)
    }

    private func refreshPreviews() {
        if completedColors.count >= emojiProgressions.count {
            currentPreview.alpha = 0
            nextPreview.alpha = 0
            return
        }

        currentPreview.alpha = 1
        nextPreview.alpha = 1
        applyVisual(spec: currentSpec, to: currentPreview, scale: 0.9)
        applyVisual(spec: nextSpec, to: nextPreview, scale: 0.72)
    }

    private func makeDot(spec: DotSpec) -> SKShapeNode {
        let radius = dotRadius(for: spec.tier)
        let node = SKShapeNode(circleOfRadius: radius)
        applyVisual(spec: spec, to: node, scale: 1.0)
        node.zPosition = 12

        dotID += 1
        let data = NSMutableDictionary()
        data["dotID"] = dotID
        data["colorIndex"] = spec.colorIndex
        data["tier"] = spec.tier
        data["isMerging"] = false
        data["radius"] = NSNumber(value: Double(radius))
        node.userData = data

        let body = SKPhysicsBody(circleOfRadius: radius)
        body.categoryBitMask = PhysicsCategory.dot
        body.collisionBitMask = PhysicsCategory.dot | PhysicsCategory.wall
        body.contactTestBitMask = PhysicsCategory.dot
        body.friction = 0.75
        body.restitution = 0.16
        body.linearDamping = 1.05
        body.angularDamping = 1.2
        body.mass = 0.08
        body.usesPreciseCollisionDetection = true
        node.physicsBody = body

        return node
    }

    private func applyVisual(spec: DotSpec, to node: SKShapeNode, scale: CGFloat) {
        node.path = nil
        node.fillColor = .clear
        node.strokeColor = .clear
        node.lineWidth = 0

        let emoji = emojiFor(spec: spec)

        let label: SKLabelNode
        if let existing = node.childNode(withName: "emojiLabel") as? SKLabelNode {
            label = existing
        } else {
            label = SKLabelNode(fontNamed: "AppleColorEmoji")
            label.name = "emojiLabel"
            label.horizontalAlignmentMode = .center
            label.verticalAlignmentMode = .center
            node.addChild(label)
        }

        label.text = emoji
        let size = emojiFontSize(for: spec.tier) * scale
        label.fontSize = size
        label.position = CGPoint(x: 0, y: -(size * 0.10))
        label.zPosition = 1
    }

    private func spawnLaunchVFX(at point: CGPoint, color: SKColor) {
        let ring = SKShapeNode(circleOfRadius: 18)
        ring.position = point
        ring.strokeColor = color.withAlphaComponent(0.95)
        ring.lineWidth = 3
        ring.fillColor = .clear
        ring.zPosition = 25
        addChild(ring)

        ring.run(SKAction.sequence([
            SKAction.group([
                SKAction.scale(to: 1.6, duration: 0.16),
                SKAction.fadeOut(withDuration: 0.16)
            ]),
            SKAction.removeFromParent()
        ]))
    }

    private func spawnMergeVFX(at point: CGPoint, color: SKColor, tier: Int) {
        let flash = SKShapeNode(circleOfRadius: 16)
        flash.position = point
        flash.fillColor = color.withAlphaComponent(0.75)
        flash.strokeColor = .clear
        flash.zPosition = 26
        addChild(flash)

        flash.run(SKAction.sequence([
            SKAction.group([
                SKAction.scale(to: 1.8, duration: 0.12),
                SKAction.fadeOut(withDuration: 0.12)
            ]),
            SKAction.removeFromParent()
        ]))

        let burst = SKEmitterNode()
        burst.particleBirthRate = 0
        burst.numParticlesToEmit = 22 + (tier * 7)
        burst.particleLifetime = 0.45
        burst.particleLifetimeRange = 0.18
        burst.particleSpeed = 120
        burst.particleSpeedRange = 45
        burst.emissionAngleRange = .pi * 2
        burst.particleAlpha = 0.9
        burst.particleAlphaRange = 0.2
        burst.particleAlphaSpeed = -1.6
        burst.particleScale = 0.12
        burst.particleScaleRange = 0.07
        burst.particleScaleSpeed = -0.15
        burst.particleColor = color
        burst.particleBlendMode = .add
        burst.position = point
        burst.zPosition = 27
        addChild(burst)

        burst.run(SKAction.sequence([
            SKAction.wait(forDuration: 0.8),
            SKAction.removeFromParent()
        ]))
    }

    private func endRound(_ state: RoundState) {
        guard roundState == .playing else { return }
        roundState = state
        cancelAiming()

        switch state {
        case .won:
            finishFeedback.notificationOccurred(.success)
            AudioServicesPlaySystemSound(1025)
            showOverlay(title: "You Win", subtitle: "All 4 fruit chains completed.\nScore \(score)\nTap to play again")
        case .lost:
            finishFeedback.notificationOccurred(.error)
            AudioServicesPlaySystemSound(1053)
            showOverlay(title: "Round Over", subtitle: "Pile reached the launch line.\nScore \(score)\nTap to retry")
        case .playing:
            return
        }
    }

    private func showOverlay(title: String, subtitle: String) {
        overlayNode.removeAllChildren()
        overlayNode.zPosition = 200

        let dim = SKShapeNode(rect: safeFrame)
        dim.fillColor = SKColor.black.withAlphaComponent(0.45)
        dim.strokeColor = .clear
        overlayNode.addChild(dim)

        let panel = SKShapeNode(rectOf: CGSize(width: min(320, safeFrame.width - 42), height: 172), cornerRadius: 22)
        panel.position = CGPoint(x: safeFrame.midX, y: safeFrame.midY)
        panel.fillColor = SKColor(red: 0.96, green: 0.92, blue: 0.82, alpha: 1.0)
        panel.strokeColor = SKColor(red: 0.67, green: 0.50, blue: 0.29, alpha: 1.0)
        panel.lineWidth = 3
        overlayNode.addChild(panel)

        let titleNode = SKLabelNode(fontNamed: "AvenirNext-Bold")
        titleNode.text = title
        titleNode.fontSize = 31
        titleNode.fontColor = SKColor(red: 0.20, green: 0.22, blue: 0.24, alpha: 1.0)
        titleNode.position = CGPoint(x: 0, y: 34)
        panel.addChild(titleNode)

        let subtitleNode = SKLabelNode(fontNamed: "AvenirNext-Medium")
        subtitleNode.text = subtitle
        subtitleNode.fontSize = 17
        subtitleNode.numberOfLines = 0
        subtitleNode.preferredMaxLayoutWidth = panel.frame.width - 28
        subtitleNode.verticalAlignmentMode = .center
        subtitleNode.horizontalAlignmentMode = .center
        subtitleNode.fontColor = SKColor(red: 0.20, green: 0.22, blue: 0.24, alpha: 0.95)
        subtitleNode.position = CGPoint(x: 0, y: -22)
        panel.addChild(subtitleNode)
    }

    private func evaluateRoundState() {
        guard roundState == .playing else { return }
        if completedColors.count >= emojiProgressions.count {
            endRound(.won)
            return
        }
        if hasDotTouchingLoseLine() {
            endRound(.lost)
        }
    }

    private func playLaunchSFX() {
        launchImpact.impactOccurred(intensity: 0.7)
        if let launchSoundName {
            run(SKAction.playSoundFileNamed(launchSoundName, waitForCompletion: false))
        } else {
            AudioServicesPlaySystemSound(1104)
        }
    }

    private func playMergeSFX() {
        mergeImpact.impactOccurred(intensity: 0.95)
        if let mergeSoundName {
            run(SKAction.playSoundFileNamed(mergeSoundName, waitForCompletion: false))
        } else {
            AudioServicesPlaySystemSound(1157)
        }
    }

    private func hasDotTouchingLoseLine() -> Bool {
        let settleSpeedSquared: CGFloat = 2800
        for case let dot as SKShapeNode in children {
            guard dot.userData?["dotID"] != nil else { continue }
            let radius = dotStoredRadius(for: dot)
            guard dot.position.y > launcherAnchor.y + 16 else { continue }
            guard dot.position.y <= launchLineY + radius + loseLineTolerance else { continue }
            guard dot.position.y + radius >= launchLineY - loseLineTolerance else { continue }

            let velocity = dot.physicsBody?.velocity ?? .zero
            let speedSquared = (velocity.dx * velocity.dx) + (velocity.dy * velocity.dy)
            if speedSquared <= settleSpeedSquared {
                return true
            }
        }
        return false
    }

    private func resolveSoundAssets() {
        mergeSoundName = availableSoundNamed("droplet") ?? availableSoundNamed("merge")
        launchSoundName = availableSoundNamed("launch")
    }

    private func availableSoundNamed(_ baseName: String) -> String? {
        let supportedExtensions = ["caf", "wav", "mp3", "m4a", "aif", "aiff"]
        for ext in supportedExtensions {
            if Bundle.main.url(forResource: baseName, withExtension: ext) != nil {
                return "\(baseName).\(ext)"
            }
        }
        return nil
    }

    private func cleanupOffscreenDots() {
        let minY = laneFrame.minY - 140
        let maxY = laneFrame.maxY + 140
        let minX = laneFrame.minX - 140
        let maxX = laneFrame.maxX + 140

        for case let dot as SKShapeNode in children {
            guard dot.userData?["dotID"] != nil else { continue }
            let pos = dot.position
            if pos.x < minX || pos.x > maxX || pos.y < minY || pos.y > maxY {
                dot.removeFromParent()
            }
        }
    }

    private func spec(for node: SKShapeNode) -> DotSpec? {
        guard
            let data = node.userData,
            let colorIndex = data["colorIndex"] as? Int,
            let tier = data["tier"] as? Int
        else {
            return nil
        }
        return DotSpec(colorIndex: colorIndex, tier: tier)
    }

    private func dotIdentifier(for node: SKShapeNode) -> Int {
        node.userData?["dotID"] as? Int ?? -1
    }

    private func pairKey(_ lhs: Int, _ rhs: Int) -> String {
        if lhs < rhs {
            return "\(lhs)-\(rhs)"
        }
        return "\(rhs)-\(lhs)"
    }

    private func isMerging(_ node: SKShapeNode) -> Bool {
        node.userData?["isMerging"] as? Bool ?? false
    }

    private func setMerging(_ value: Bool, on node: SKShapeNode) {
        node.userData?["isMerging"] = value
    }

    private func randomSpec() -> DotSpec {
        let availableColors = (0..<emojiProgressions.count).filter { !completedColors.contains($0) }
        let chosenColor = availableColors.randomElement() ?? 0
        return DotSpec(colorIndex: chosenColor, tier: 0)
    }

    private func emojiFor(spec: DotSpec) -> String {
        let safeColorIndex = Swift.max(0, Swift.min(spec.colorIndex, emojiProgressions.count - 1))
        let progression = emojiProgressions[safeColorIndex]
        let safeTier = Swift.max(0, Swift.min(spec.tier, progression.count - 1))
        return progression[safeTier]
    }

    private func scoreForMerge(tier: Int, completedChain: Bool) -> Int {
        let safeTier = Swift.max(0, Swift.min(tier, maxTier))
        let base = Int(pow(2.0, Double(safeTier))) * 10
        return completedChain ? base * 2 : base
    }

    private func dotRadius(for tier: Int) -> CGFloat {
        let safeTier = Swift.max(0, Swift.min(tier, Layout.tierPhysicsRadii.count - 1))
        return Layout.tierPhysicsRadii[safeTier]
    }

    private func emojiFontSize(for tier: Int) -> CGFloat {
        let safeTier = Swift.max(0, Swift.min(tier, Layout.tierEmojiSizes.count - 1))
        return Layout.tierEmojiSizes[safeTier]
    }

    private func dotStoredRadius(for node: SKShapeNode) -> CGFloat {
        if let number = node.userData?["radius"] as? NSNumber {
            return CGFloat(truncating: number)
        }
        if let radius = node.userData?["radius"] as? CGFloat {
            return radius
        }
        if let tier = node.userData?["tier"] as? Int {
            return dotRadius(for: tier)
        }
        return dotRadius(for: 0)
    }

    private func safePlayableFrame() -> CGRect {
        let insets = view?.safeAreaInsets ?? .zero
        let minX = insets.left
        let minY = insets.bottom
        let width = max(100, size.width - insets.left - insets.right)
        let height = max(100, size.height - insets.top - insets.bottom)
        return CGRect(x: minX, y: minY, width: width, height: height)
    }

    private func clamped(_ value: CGFloat, min lowerBound: CGFloat, max upperBound: CGFloat) -> CGFloat {
        Swift.max(lowerBound, Swift.min(upperBound, value))
    }
}
