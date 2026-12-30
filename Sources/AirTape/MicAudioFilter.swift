import Foundation

struct MicAudioFilter {
  // Transposed direct form II. Both sections use the same normalized denominator form.
  private struct Biquad {
    let b0, b1, b2, a1, a2: Double
    var z1 = 0.0
    var z2 = 0.0

    init(rate: Double, frequency: Double, q: Double, highPass: Bool) {
      let omega = 2 * Double.pi * frequency / rate
      let cosine = cos(omega)
      let scale = 1 / (1 + sin(omega) / (2 * q))
      a1 = -2 * cosine * scale
      a2 = 2 * scale - 1
      b0 = highPass ? (1 + cosine) * scale / 2 : scale
      b1 = highPass ? -2 * b0 : a1
      b2 = b0
    }

    mutating func apply(_ x: Double) -> Double {
      let y = b0 * x + z1
      z1 = b1 * x - a1 * y + z2
      z2 = b2 * x - a2 * y
      if abs(z1) < 1e-25 { z1 = 0 }
      if abs(z2) < 1e-25 { z2 = 0 }
      return y
    }
  }

  private var rate = 0.0
  private var highPass = Biquad(rate: 48000, frequency: 85, q: 1 / sqrt(2), highPass: true)
  private var notch = Biquad(rate: 48000, frequency: 100, q: 6, highPass: false)

  mutating func reset() {
    highPass.z1 = 0
    highPass.z2 = 0
    notch.z1 = 0
    notch.z2 = 0
  }

  mutating func process(_ samples: inout [Float], sampleRate: Double) {
    guard sampleRate.isFinite, sampleRate > 250 else {
      for i in samples.indices where !samples[i].isFinite { samples[i] = 0 }
      return
    }
    if rate != sampleRate {
      rate = sampleRate
      highPass = Biquad(rate: rate, frequency: 85, q: 1 / sqrt(2), highPass: true)
      notch = Biquad(rate: rate, frequency: 100, q: 6, highPass: false)
    }
    for i in samples.indices {
      let x = samples[i].isFinite ? Double(samples[i]) : 0.0
      let y = Float(notch.apply(highPass.apply(x)))
      if y.isFinite {
        samples[i] = y
      } else {
        reset()
        samples[i] = 0
      }
    }
  }
}
