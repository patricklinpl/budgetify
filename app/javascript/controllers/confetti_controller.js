import { Controller } from "@hotwired/stimulus"

// #66 LOAN-08 (#302) [reference, captured 2026-12-02]: opening the Celebrate
// modal fires a confetti animation (canvas) over the page behind the modal.
// The burst runs a few seconds and cleans itself up; firing again restarts.
export default class extends Controller {
  static targets = [ "canvas" ]

  disconnect() { this.stop() }

  fire() {
    const canvas = this.canvasTarget
    const ctx = canvas.getContext("2d")
    canvas.width = window.innerWidth
    canvas.height = window.innerHeight
    canvas.hidden = false
    this.stop()

    const colors = [ "#5b5bd6", "#22a06b", "#e8a13d", "#d64550", "#3d9be8" ]
    this.particles = Array.from({ length: 160 }, () => ({
      x: Math.random() * canvas.width,
      y: -20 - Math.random() * canvas.height * 0.4,
      w: 6 + Math.random() * 6,
      h: 8 + Math.random() * 8,
      vy: 2 + Math.random() * 3,
      vx: -1.5 + Math.random() * 3,
      rot: Math.random() * Math.PI,
      vr: -0.1 + Math.random() * 0.2,
      color: colors[Math.floor(Math.random() * colors.length)]
    }))
    this.startedAt = performance.now()

    const step = (now) => {
      const elapsed = now - this.startedAt
      ctx.clearRect(0, 0, canvas.width, canvas.height)
      for (const p of this.particles) {
        p.x += p.vx
        p.y += p.vy
        p.rot += p.vr
        ctx.save()
        ctx.translate(p.x, p.y)
        ctx.rotate(p.rot)
        ctx.fillStyle = p.color
        ctx.fillRect(-p.w / 2, -p.h / 2, p.w, p.h)
        ctx.restore()
      }
      if (elapsed < 4500) {
        this.frame = requestAnimationFrame(step)
      } else {
        this.stop()
      }
    }
    this.frame = requestAnimationFrame(step)
  }

  stop() {
    if (this.frame) cancelAnimationFrame(this.frame)
    this.frame = null
    if (this.hasCanvasTarget) {
      const ctx = this.canvasTarget.getContext("2d")
      ctx.clearRect(0, 0, this.canvasTarget.width, this.canvasTarget.height)
      this.canvasTarget.hidden = true
    }
  }
}
