// cutout.swift — macOS Vision 前景主体抠图（macOS 14+，零依赖）
// 编译: swiftc -O cutout.swift -o cutout
// 用法: ./cutout input.png output.png
import Foundation
import Vision
import CoreImage
import AppKit

let args = CommandLine.arguments
guard args.count == 3 else { print("usage: cutout <input> <output>"); exit(1) }
let inputURL = URL(fileURLWithPath: args[1])
let outputURL = URL(fileURLWithPath: args[2])

guard let ciImage = CIImage(contentsOf: inputURL) else { print("cannot load \(args[1])"); exit(2) }

let request = VNGenerateForegroundInstanceMaskRequest()
let handler = VNImageRequestHandler(ciImage: ciImage)
try handler.perform([request])

guard let result = request.results?.first else { print("no subject found"); exit(3) }

let maskPixelBuffer = try result.generateScaledMaskForImage(forInstances: result.allInstances, from: handler)
let maskImage = CIImage(cvPixelBuffer: maskPixelBuffer)

let blend = CIFilter(name: "CIBlendWithMask")!
blend.setValue(ciImage, forKey: kCIInputImageKey)
blend.setValue(CIImage(color: .clear).cropped(to: ciImage.extent), forKey: kCIInputBackgroundImageKey)
blend.setValue(maskImage, forKey: kCIInputMaskImageKey)

let output = blend.outputImage!
let context = CIContext()
guard let cgImage = context.createCGImage(output, from: output.extent) else { print("render failed"); exit(4) }
let rep = NSBitmapImageRep(cgImage: cgImage)
guard let png = rep.representation(using: .png, properties: [:]) else { print("png encode failed"); exit(5) }
try png.write(to: outputURL)
print("saved \(args[2])")
