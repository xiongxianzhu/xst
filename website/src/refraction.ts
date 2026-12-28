// The red and green channels encode the horizontal and vertical offsets of a
// convex rim. The compositor samples the live backdrop, never the foreground.
function rimMap(width: number, height: number, scale: number, corner: number) {
  const canvas = document.createElement('canvas');
  canvas.width = width;
  canvas.height = height;
  const context = canvas.getContext('2d');
  if (!context) return;
  const pixels = context.createImageData(width, height);
  const radius = Math.min(corner, height / 2);
  const rim = Math.min(radius / 2, scale * .55);
  for (let y = 0; y < height; y++) {
    for (let x = 0; x < width; x++) {
      const dx = x - Math.max(radius, Math.min(width - radius, x));
      const dy = y - Math.max(radius, Math.min(height - radius, y));
      const d = Math.hypot(dx, dy);
      const edge = Math.max(0, 1 - Math.abs(radius - d) / rim);
      const curve = edge * edge * (3 - 2 * edge) * 125 / Math.max(d, 1);
      const index = (y * width + x) * 4;
      pixels.data[index] = 128 - dx * curve;
      pixels.data[index + 1] = 128 - dy * curve;
      pixels.data[index + 3] = 255;
    }
  }
  context.putImageData(pixels, 0, 0);
  return canvas.toDataURL();
}

export function refract() {
  if (!CSS.supports('backdrop-filter', 'url("#lens")')) return;
  const svg = 'http://www.w3.org/2000/svg';
  const defs = document.getElementById('lenses')!;
  document.querySelectorAll<HTMLElement>('[data-lens]').forEach((surface, index) => {
    const filter = document.createElementNS(svg, 'filter');
    const image = document.createElementNS(svg, 'feImage');
    const displacement = document.createElementNS(svg, 'feDisplacementMap');
    filter.id = 'lens-' + index;
    filter.setAttribute('color-interpolation-filters', 'sRGB');
    filter.setAttribute('x', '0');
    filter.setAttribute('y', '0');
    filter.setAttribute('width', '100%');
    filter.setAttribute('height', '100%');
    image.setAttribute('preserveAspectRatio', 'none');
    image.setAttribute('result', 'rim');
    const scale = surface.classList.contains('installer') ? 22 : 16;
    displacement.setAttribute('in', 'SourceGraphic');
    displacement.setAttribute('in2', 'rim');
    displacement.setAttribute('xChannelSelector', 'R');
    displacement.setAttribute('yChannelSelector', 'G');
    displacement.setAttribute('scale', String(scale));
    filter.append(image, displacement);
    defs.append(filter);
    // Only re-create the map on a layout change, never during scrolling.
    new ResizeObserver(() => {
      const { offsetWidth, offsetHeight } = surface;
      if (!offsetWidth || !offsetHeight) return;
      const map = rimMap(offsetWidth, offsetHeight, scale, parseFloat(getComputedStyle(surface).borderTopLeftRadius));
      if (!map) return;
      image.setAttribute('href', map);
      surface.style.setProperty('--lens', 'url("#' + filter.id + '")');
    }).observe(surface);
  });
}
