//
//  CoordinateMappingTests.swift
//  CrossPointer Tests
//
//  Tests for coordinate mapping between Mac and iPad screens
//

import Foundation
import Testing

@Suite("Coordinate Mapping Tests")
struct CoordinateMappingTests {
    
    // Mac screen: 1920x1080 (typical MacBook Air)
    // iPad screen: 2048x1536 (iPad Air 2 retina)
    
    @Test("Mac to iPad X coordinate mapping")
    func testXMapping() {
        let macWidth: UInt16 = 1920
        let iPadWidth: UInt16 = 2048
        
        // Test left edge
        let leftMac: UInt16 = 0
        let leftIPad = mapX(leftMac, macWidth: macWidth, iPadWidth: iPadWidth)
        #expect(leftIPad == 0)
        
        // Test right edge
        let rightMac: UInt16 = macWidth - 1
        let rightIPad = mapX(rightMac, macWidth: macWidth, iPadWidth: iPadWidth)
        #expect(rightIPad == iPadWidth - 1)
        
        // Test center
        let centerMac: UInt16 = macWidth / 2
        let centerIPad = mapX(centerMac, macWidth: macWidth, iPadWidth: iPadWidth)
        #expect(centerIPad == iPadWidth / 2)
        
        // Test quarter
        let quarterMac: UInt16 = macWidth / 4
        let quarterIPad = mapX(quarterMac, macWidth: macWidth, iPadWidth: iPadWidth)
        #expect(quarterIPad == iPadWidth / 4)
    }
    
    @Test("Mac to iPad Y coordinate mapping (flipped)")
    func testYMapping() {
        let macHeight: UInt16 = 1080
        let iPadHeight: UInt16 = 1536
        
        // Mac origin is bottom-left, iPad is top-left
        // Mac Y=0 (bottom) -> iPad Y=max (bottom)
        let macBottom: UInt16 = 0
        let iPadBottom = mapY(macBottom, macHeight: macHeight, iPadHeight: iPadHeight)
        #expect(iPadBottom == iPadHeight - 1)
        
        // Mac Y=max (top) -> iPad Y=0 (top)
        let macTop: UInt16 = macHeight - 1
        let iPadTop = mapY(macTop, macHeight: macHeight, iPadHeight: iPadHeight)
        #expect(iPadTop == 0)
        
        // Test center
        let centerMac: UInt16 = macHeight / 2
        let centerIPad = mapY(centerMac, macHeight: macHeight, iPadHeight: iPadHeight)
        #expect(centerIPad == iPadHeight / 2)
    }
    
    @Test("Same resolution mapping (identity)")
    func testSameResolutionMapping() {
        let width: UInt16 = 1920
        let height: UInt16 = 1080
        
        for x in [0, 100, 500, 1000, width/2, width-1] {
            let mappedX = mapX(UInt16(x), macWidth: width, iPadWidth: width)
            #expect(mappedX == UInt16(x), "X mapping failed at \(x)")
        }
        
        for y in [0, 100, 300, 500, height/2, height-1] {
            let mappedY = mapY(UInt16(y), macHeight: height, iPadHeight: height)
            #expect(mappedY == UInt16(height - 1 - y), "Y mapping failed at \(y)")
        }
    }
    
    @Test("Different aspect ratios")
    func testDifferentAspectRatios() {
        // Mac: 16:9 (1920x1080)
        // iPad: 4:3 (2048x1536)
        let macWidth: UInt16 = 1920
        let macHeight: UInt16 = 1080
        let iPadWidth: UInt16 = 2048
        let iPadHeight: UInt16 = 1536
        
        // Corners
        let corners: [(UInt16, UInt16, UInt16, UInt16)] = [
            (0, 0, 0, iPadHeight - 1),           // Bottom-left
            (macWidth - 1, 0, iPadWidth - 1, iPadHeight - 1), // Bottom-right
            (0, macHeight - 1, 0, 0),            // Top-left
            (macWidth - 1, macHeight - 1, iPadWidth - 1, 0),   // Top-right
        ]
        
        for (macX, macY, expectedIPadX, expectedIPadY) in corners {
            let mappedX = mapX(macX, macWidth: macWidth, iPadWidth: iPadWidth)
            let mappedY = mapY(macY, macHeight: macHeight, iPadHeight: iPadHeight)
            #expect(mappedX == expectedIPadX, "X corner mapping failed")
            #expect(mappedY == expectedIPadY, "Y corner mapping failed")
        }
    }
    
    @Test("Round-trip mapping preserves relative positions")
    func testRoundTripRelative() {
        let macWidth: UInt16 = 1920
        let macHeight: UInt16 = 1080
        let iPadWidth: UInt16 = 2048
        let iPadHeight: UInt16 = 1536
        
        // Map several points and verify relative distances are preserved proportionally
        let points: [(UInt16, UInt16)] = [
            (100, 100),
            (500, 300),
            (1000, 500),
            (1500, 800),
        ]
        
        var mappedPoints: [(UInt16, UInt16)] = []
        for (x, y) in points {
            let mx = mapX(x, macWidth: macWidth, iPadWidth: iPadWidth)
            let my = mapY(y, macHeight: macHeight, iPadHeight: iPadHeight)
            mappedPoints.append((mx, my))
        }
        
        // Check that relative X distances scale correctly
        for i in 1..<mappedPoints.count {
            let macDX = Double(points[i].0 - points[i-1].0) / Double(macWidth)
            let iPadDX = Double(mappedPoints[i].0 - mappedPoints[i-1].0) / Double(iPadWidth)
            #expect(abs(macDX - iPadDX) < 0.01, "X relative distance not preserved")
        }
    }
    
    @Test("Edge cases")
    func testEdgeCases() {
        // Zero dimensions (should not crash)
        let zeroX = mapX(100, macWidth: 0, iPadWidth: 1920)
        #expect(zeroX == 100) // Falls back to identity
        
        let zeroY = mapY(100, macHeight: 0, iPadHeight: 1080)
        #expect(zeroY == 100)
        
        // Very large dimensions
        let largeX = mapX(1000, macWidth: 10000, iPadWidth: 5000)
        #expect(largeX == 500)
        
        let largeY = mapY(1000, macHeight: 10000, iPadHeight: 5000)
        #expect(largeY == 4000 - 1) // Flipped
    }
}

// MARK: - Mapping Functions (copied from OwnershipManager for testing)

func mapX(_ x: UInt16, macWidth: UInt16, iPadWidth: UInt16) -> UInt16 {
    if macWidth == 0 || iPadWidth == 0 { return x }
    let ratio = Double(x) / Double(macWidth)
    let mapped = ratio * Double(iPadWidth)
    return UInt16(min(max(mapped, 0), Double(iPadWidth - 1)))
}

func mapY(_ y: UInt16, macHeight: UInt16, iPadHeight: UInt16) -> UInt16 {
    if macHeight == 0 || iPadHeight == 0 { return y }
    let flippedY = Double(macHeight - 1 - y)
    let ratio = flippedY / Double(macHeight)
    let mapped = ratio * Double(iPadHeight)
    let result = Double(iPadHeight - 1) - mapped
    return UInt16(min(max(result, 0), Double(iPadHeight - 1)))
}
