// Our own icons (assets/icons/*.svg) as classes: icon-tray draws tray.svg in the text's colour, at its
// own size, 20 by 20 (16 for a name ending in -16), filling the box when a class sets another size. The apps draw the same files (apple/Icons.xcassets).
const plugin = require("tailwindcss/plugin")
const fs = require("fs")
const path = require("path")

module.exports = plugin(function({matchComponents}) {
  const dir = path.join(__dirname, "icons")
  const values = {}
  fs.readdirSync(dir).filter(file => file.endsWith(".svg")).forEach(file => {
    const name = path.basename(file, ".svg")
    values[name] = {name, file: path.join(dir, file)}
  })
  matchComponents({
    "icon": ({file}) => {
      const svg = encodeURIComponent(fs.readFileSync(file).toString().replace(/\s*\r?\n\s*/g, ""))
      const size = `${svg.match(/width%3D%22(\d+)/)[1]}px`
      const mask = `url('data:image/svg+xml;utf8,${svg}') center / 100% 100% no-repeat`
      return {
        "-webkit-mask": mask,
        "mask": mask,
        "background-color": "currentColor",
        "vertical-align": "middle",
        "display": "inline-block",
        "flex": "none",
        "width": size,
        "height": size
      }
    }
  }, {values})
})
