// KagiStore QR encoder.
//
// A small, dependency-free QR Code generator used by the site for the install
// links: the hero shows the current page as a code on desktop, and the install
// and link pages show the address a phone needs to open. Byte mode, error
// correction level M, versions 1 to 10 — enough for every URL this site prints,
// and small enough to stay auditable next to the page that uses it.
//
// The encoder follows ISO/IEC 18004: data encoding, Reed-Solomon blocks over
// GF(256), interleaving, function patterns, the eight data masks with their
// penalty rules, then format and version information. `KagiQR.svg(text)` returns
// an inline SVG string; `KagiQR.matrix(text)` returns the module grid for tests.
(function (global) {
  "use strict";

  var EC_LEVEL_M = 0;

  // version: [ecCodewordsPerBlock, [blockCount, dataCodewords], ...]
  var BLOCKS_M = {
    1: [10, [1, 16]],
    2: [16, [1, 28]],
    3: [26, [1, 44]],
    4: [18, [2, 32]],
    5: [24, [2, 43]],
    6: [16, [4, 27]],
    7: [18, [4, 31]],
    8: [22, [2, 38], [2, 39]],
    9: [22, [3, 36], [2, 37]],
    10: [26, [4, 43], [1, 44]]
  };

  var ALIGNMENT = {
    1: [],
    2: [6, 18],
    3: [6, 22],
    4: [6, 26],
    5: [6, 30],
    6: [6, 34],
    7: [6, 22, 38],
    8: [6, 24, 42],
    9: [6, 26, 46],
    10: [6, 28, 50]
  };

  var FORMAT_EC_BITS = { L: 1, M: 0, Q: 3, H: 2 };
  var FORMAT_MASK = 0x5412;

  /* ------------------------------------------------------- GF(256) maths */

  var EXP = new Uint8Array(512);
  var LOG = new Uint8Array(256);
  (function () {
    var x = 1;
    for (var i = 0; i < 255; i += 1) {
      EXP[i] = x;
      LOG[x] = i;
      x <<= 1;
      if (x & 0x100) { x ^= 0x11d; }
    }
    for (var j = 255; j < 512; j += 1) { EXP[j] = EXP[j - 255]; }
  })();

  function gfMultiply(a, b) {
    if (a === 0 || b === 0) { return 0; }
    return EXP[LOG[a] + LOG[b]];
  }

  function generatorPolynomial(degree) {
    var poly = [1];
    for (var i = 0; i < degree; i += 1) {
      var next = new Array(poly.length + 1).fill(0);
      for (var j = 0; j < poly.length; j += 1) {
        next[j] ^= poly[j];
        next[j + 1] ^= gfMultiply(poly[j], EXP[i]);
      }
      poly = next;
    }
    return poly;
  }

  function reedSolomon(data, ecCount) {
    var generator = generatorPolynomial(ecCount);
    var remainder = new Array(ecCount).fill(0);
    for (var i = 0; i < data.length; i += 1) {
      var factor = data[i] ^ remainder[0];
      remainder.shift();
      remainder.push(0);
      if (factor !== 0) {
        for (var j = 0; j < ecCount; j += 1) {
          remainder[j] ^= gfMultiply(generator[j + 1], factor);
        }
      }
    }
    return remainder;
  }

  /* ------------------------------------------------------ data encoding */

  function dataCapacityBytes(version) {
    var spec = BLOCKS_M[version];
    var total = 0;
    for (var i = 1; i < spec.length; i += 1) {
      total += spec[i][0] * spec[i][1];
    }
    return total;
  }

  function chooseVersion(text) {
    // The byte-mode header is 4 + 8 bits below version 10 and 4 + 16 at or
    // above it; both are accounted for before the payload is measured.
    for (var version = 1; version <= 10; version += 1) {
      var capacity = dataCapacityBytes(version);
      var headerBits = version >= 10 ? 20 : 12;
      if (headerBits + text.length * 8 <= capacity * 8) { return version; }
    }
    return 0;
  }

  function encodeData(text, version) {
    var bytes = [];
    for (var i = 0; i < text.length; i += 1) {
      var code = text.charCodeAt(i);
      if (code > 0x7f) {
        // The site only encodes URLs, but a non-ASCII character must still round
        // trip: encode it as UTF-8 rather than truncating it to one byte.
        var encoded = unescape(encodeURIComponent(text.charAt(i)));
        for (var k = 0; k < encoded.length; k += 1) { bytes.push(encoded.charCodeAt(k)); }
      } else {
        bytes.push(code);
      }
    }
    var bits = [];
    function push(value, length) {
      for (var bit = length - 1; bit >= 0; bit -= 1) { bits.push((value >> bit) & 1); }
    }
    push(0b0100, 4);
    push(bytes.length, version >= 10 ? 16 : 8);
    for (var b = 0; b < bytes.length; b += 1) { push(bytes[b], 8); }
    var capacityBits = dataCapacityBytes(version) * 8;
    var terminator = Math.min(4, capacityBits - bits.length);
    push(0, terminator);
    while (bits.length % 8 !== 0) { bits.push(0); }
    var codewords = [];
    for (var index = 0; index < bits.length; index += 8) {
      var byte = 0;
      for (var offset = 0; offset < 8; offset += 1) { byte = (byte << 1) | bits[index + offset]; }
      codewords.push(byte);
    }
    var pad = [0xec, 0x11];
    var padIndex = 0;
    while (codewords.length < dataCapacityBytes(version)) {
      codewords.push(pad[padIndex % 2]);
      padIndex += 1;
    }
    return codewords;
  }

  function interleave(codewords, version) {
    var spec = BLOCKS_M[version];
    var ecCount = spec[0];
    var blocks = [];
    var offset = 0;
    for (var group = 1; group < spec.length; group += 1) {
      var count = spec[group][0];
      var size = spec[group][1];
      for (var i = 0; i < count; i += 1) {
        var data = codewords.slice(offset, offset + size);
        offset += size;
        blocks.push({ data: data, ec: reedSolomon(data, ecCount) });
      }
    }
    var result = [];
    var longest = blocks.reduce(function (max, block) { return Math.max(max, block.data.length); }, 0);
    for (var column = 0; column < longest; column += 1) {
      for (var b = 0; b < blocks.length; b += 1) {
        if (column < blocks[b].data.length) { result.push(blocks[b].data[column]); }
      }
    }
    for (var e = 0; e < ecCount; e += 1) {
      for (var block = 0; block < blocks.length; block += 1) { result.push(blocks[block].ec[e]); }
    }
    return result;
  }

  /* -------------------------------------------------------------- matrix */

  function size(version) { return version * 4 + 17; }

  function emptyGrid(dimension) {
    var grid = [];
    for (var y = 0; y < dimension; y += 1) {
      grid.push(new Array(dimension).fill(null));
    }
    return grid;
  }

  function placeFinder(grid, x, y) {
    for (var dy = -1; dy <= 7; dy += 1) {
      for (var dx = -1; dx <= 7; dx += 1) {
        var px = x + dx;
        var py = y + dy;
        if (px < 0 || py < 0 || py >= grid.length || px >= grid.length) { continue; }
        var inner = (dx >= 0 && dx <= 6 && (dy === 0 || dy === 6)) ||
          (dy >= 0 && dy <= 6 && (dx === 0 || dx === 6)) ||
          (dx >= 2 && dx <= 4 && dy >= 2 && dy <= 4);
        grid[py][px] = inner ? 1 : 0;
      }
    }
  }

  function placeAlignment(grid, version) {
    var centers = ALIGNMENT[version];
    var dimension = grid.length;
    for (var i = 0; i < centers.length; i += 1) {
      for (var j = 0; j < centers.length; j += 1) {
        var cx = centers[i];
        var cy = centers[j];
        // Only the three centres that land on a finder are skipped. The others
        // may sit on a timing line, which is broken there rather than kept.
        var onFinder =
          (cx <= 8 && cy <= 8) ||
          (cx >= dimension - 9 && cy <= 8) ||
          (cx <= 8 && cy >= dimension - 9);
        if (onFinder) { continue; }
        for (var dy = -2; dy <= 2; dy += 1) {
          for (var dx = -2; dx <= 2; dx += 1) {
            var ring = Math.max(Math.abs(dx), Math.abs(dy));
            grid[cy + dy][cx + dx] = ring === 1 ? 0 : 1;
          }
        }
      }
    }
  }

  function placeFunctionPatterns(grid, version) {
    var dimension = grid.length;
    placeFinder(grid, 0, 0);
    placeFinder(grid, dimension - 7, 0);
    placeFinder(grid, 0, dimension - 7);
    placeAlignment(grid, version);
    for (var i = 8; i < dimension - 8; i += 1) {
      var dark = i % 2 === 0;
      if (grid[6][i] === null) { grid[6][i] = dark ? 1 : 0; }
      if (grid[i][6] === null) { grid[i][6] = dark ? 1 : 0; }
    }
    grid[dimension - 8][8] = 1;
    // Reserve the format areas so data placement skips them.
    for (var f = 0; f < 9; f += 1) {
      if (grid[8][f] === null) { grid[8][f] = 0; }
      if (grid[f][8] === null) { grid[f][8] = 0; }
    }
    for (var g = 0; g < 8; g += 1) {
      if (grid[8][dimension - 1 - g] === null) { grid[8][dimension - 1 - g] = 0; }
      if (grid[dimension - 1 - g][8] === null) { grid[dimension - 1 - g][8] = 0; }
    }
    if (version >= 7) {
      for (var v = 0; v < 6; v += 1) {
        for (var w = 0; w < 3; w += 1) {
          grid[dimension - 11 + w][v] = 0;
          grid[v][dimension - 11 + w] = 0;
        }
      }
    }
  }

  function placeData(grid, bits) {
    var dimension = grid.length;
    var index = 0;
    var upward = true;
    for (var right = dimension - 1; right >= 1; right -= 2) {
      if (right === 6) { right = 5; }
      for (var step = 0; step < dimension; step += 1) {
        var y = upward ? dimension - 1 - step : step;
        for (var offset = 0; offset < 2; offset += 1) {
          var x = right - offset;
          if (grid[y][x] !== null) { continue; }
          var bit = index < bits.length ? bits[index] : 0;
          grid[y][x] = bit;
          index += 1;
        }
      }
      upward = !upward;
    }
  }

  function maskBit(mask, x, y) {
    switch (mask) {
      case 0: return (x + y) % 2 === 0;
      case 1: return y % 2 === 0;
      case 2: return x % 3 === 0;
      case 3: return (x + y) % 3 === 0;
      case 4: return (Math.floor(y / 2) + Math.floor(x / 3)) % 2 === 0;
      case 5: return ((x * y) % 2) + ((x * y) % 3) === 0;
      case 6: return (((x * y) % 2) + ((x * y) % 3)) % 2 === 0;
      case 7: return (((x + y) % 2) + ((x * y) % 3)) % 2 === 0;
      default: return false;
    }
  }

  function isFunctionModule(version, x, y) {
    var dimension = size(version);
    if (x < 9 && y < 9) { return true; }
    if (x >= dimension - 8 && y < 9) { return true; }
    if (x < 9 && y >= dimension - 8) { return true; }
    if (x === 6 || y === 6) { return true; }
    var centers = ALIGNMENT[version];
    for (var i = 0; i < centers.length; i += 1) {
      for (var j = 0; j < centers.length; j += 1) {
        var cx = centers[i];
        var cy = centers[j];
        if (Math.abs(x - cx) <= 2 && Math.abs(y - cy) <= 2) {
          // Alignment patterns never sit on the finders' corners.
          var onFinder =
            (cx <= 8 && cy <= 8) ||
            (cx >= dimension - 9 && cy <= 8) ||
            (cx <= 8 && cy >= dimension - 9);
          if (!onFinder) { return true; }
        }
      }
    }
    if (version >= 7) {
      if (x < 6 && y >= dimension - 11 && y <= dimension - 9) { return true; }
      if (y < 6 && x >= dimension - 11 && x <= dimension - 9) { return true; }
    }
    return false;
  }

  function applyMask(grid, version, mask) {
    var masked = grid.map(function (row) { return row.slice(); });
    for (var y = 0; y < grid.length; y += 1) {
      for (var x = 0; x < grid.length; x += 1) {
        if (isFunctionModule(version, x, y)) { continue; }
        if (maskBit(mask, x, y)) { masked[y][x] = grid[y][x] ^ 1; }
      }
    }
    return masked;
  }

  function formatBits(mask) {
    var data = (FORMAT_EC_BITS.M << 3) | mask;
    var remainder = data;
    for (var i = 0; i < 10; i += 1) {
      remainder = (remainder << 1) ^ ((remainder >> 9) * 0x537);
    }
    return ((data << 10) | remainder) ^ FORMAT_MASK;
  }

  function versionBits(version) {
    var remainder = version;
    for (var i = 0; i < 12; i += 1) {
      remainder = (remainder << 1) ^ ((remainder >> 11) * 0x1f25);
    }
    return (version << 12) | remainder;
  }

  function placeFormat(grid, version, mask) {
    var dimension = grid.length;
    var bits = formatBits(mask);
    function bit(index) { return (bits >> index) & 1; }
    // Around the top-left finder.
    grid[8][0] = bit(14);
    grid[8][1] = bit(13);
    grid[8][2] = bit(12);
    grid[8][3] = bit(11);
    grid[8][4] = bit(10);
    grid[8][5] = bit(9);
    grid[8][7] = bit(8);
    grid[8][8] = bit(7);
    grid[7][8] = bit(6);
    grid[5][8] = bit(5);
    grid[4][8] = bit(4);
    grid[3][8] = bit(3);
    grid[2][8] = bit(2);
    grid[1][8] = bit(1);
    grid[0][8] = bit(0);
    // The copy beside the other two finders.
    for (var i = 0; i < 8; i += 1) {
      grid[dimension - 1 - i][8] = bit(i);
      grid[8][dimension - 1 - i] = bit(15 - i);
    }
    grid[dimension - 8][8] = 1;
    if (version >= 7) {
      var vbits = versionBits(version);
      for (var v = 0; v < 18; v += 1) {
        var value = (vbits >> v) & 1;
        var a = Math.floor(v / 3);
        var b = v % 3;
        grid[dimension - 11 + b][a] = value;
        grid[a][dimension - 11 + b] = value;
      }
    }
  }

  function penalty(grid) {
    var dimension = grid.length;
    var score = 0;
    function runScore(line) {
      var total = 0;
      var runLength = 1;
      for (var i = 1; i <= line.length; i += 1) {
        if (i < line.length && line[i] === line[i - 1]) {
          runLength += 1;
        } else {
          if (runLength >= 5) { total += 3 + (runLength - 5); }
          runLength = 1;
        }
      }
      return total;
    }
    for (var y = 0; y < dimension; y += 1) {
      score += runScore(grid[y]);
      score += runScore(grid.map(function (row) { return row[y]; }));
    }
    for (var by = 0; by < dimension - 1; by += 1) {
      for (var bx = 0; bx < dimension - 1; bx += 1) {
        var value = grid[by][bx];
        if (value === grid[by][bx + 1] && value === grid[by + 1][bx] && value === grid[by + 1][bx + 1]) {
          score += 3;
        }
      }
    }
    var pattern = [1, 0, 1, 1, 1, 0, 1];
    function matches(line, start) {
      for (var i = 0; i < 7; i += 1) {
        if (line[start + i] !== pattern[i]) { return false; }
      }
      var before = line.slice(Math.max(0, start - 4), start);
      var after = line.slice(start + 7, start + 11);
      var beforeClear = before.every(function (value) { return value === 0; }) && before.length === 4;
      var afterClear = after.every(function (value) { return value === 0; }) && after.length === 4;
      return beforeClear || afterClear;
    }
    var lines = [];
    for (var r = 0; r < dimension; r += 1) {
      lines.push(grid[r]);
      lines.push(grid.map(function (row) { return row[r]; }));
    }
    lines.forEach(function (line) {
      for (var start = 0; start + 7 <= line.length; start += 1) {
        if (matches(line, start)) { score += 40; }
      }
    });
    var dark = 0;
    for (var y2 = 0; y2 < dimension; y2 += 1) {
      for (var x2 = 0; x2 < dimension; x2 += 1) { dark += grid[y2][x2]; }
    }
    var ratio = Math.abs((dark * 100) / (dimension * dimension) - 50);
    score += Math.floor(ratio / 5) * 10;
    return score;
  }

  function build(text) {
    var version = chooseVersion(text);
    if (!version) { return null; }
    var codewords = encodeData(text, version);
    var bits = [];
    interleave(codewords, version).forEach(function (byte) {
      for (var bit = 7; bit >= 0; bit -= 1) { bits.push((byte >> bit) & 1); }
    });
    var grid = emptyGrid(size(version));
    placeFunctionPatterns(grid, version);
    placeData(grid, bits);
    var best = null;
    var bestScore = Infinity;
    for (var mask = 0; mask < 8; mask += 1) {
      var candidate = applyMask(grid, version, mask);
      placeFormat(candidate, version, mask);
      var score = penalty(candidate);
      if (score < bestScore) {
        bestScore = score;
        best = candidate;
      }
    }
    return best;
  }

  /* ------------------------------------------------------------- public */

  function matrix(text) {
    var grid = build(String(text));
    if (!grid) { return null; }
    return grid.map(function (row) { return row.map(function (value) { return value ? 1 : 0; }); });
  }

  function svg(text, options) {
    var settings = options || {};
    var grid = matrix(text);
    if (!grid) { return ""; }
    var quiet = typeof settings.quiet === "number" ? settings.quiet : 4;
    var dimension = grid.length + quiet * 2;
    var parts = [];
    for (var y = 0; y < grid.length; y += 1) {
      var runStart = -1;
      for (var x = 0; x <= grid.length; x += 1) {
        var dark = x < grid.length && grid[y][x] === 1;
        if (dark && runStart < 0) { runStart = x; }
        if (!dark && runStart >= 0) {
          parts.push("M" + (runStart + quiet) + " " + (y + quiet) + "h" + (x - runStart) + "v1h-" + (x - runStart) + "z");
          runStart = -1;
        }
      }
    }
    var label = settings.label ? String(settings.label) : "";
    var labelAttrs = label
      ? 'role="img" aria-label="' + label.replace(/"/g, "&quot;") + '"'
      : 'role="img" aria-label="QR code"';
    return '<svg xmlns="http://www.w3.org/2000/svg" viewBox="0 0 ' + dimension + " " + dimension +
      '" width="' + (settings.size || 200) + '" height="' + (settings.size || 200) +
      '" shape-rendering="crispEdges" ' + labelAttrs + '><rect width="' + dimension +
      '" height="' + dimension + '" fill="#ffffff"/><path fill="#000000" d="' + parts.join("") +
      '"/></svg>';
  }

  global.KagiQR = { matrix: matrix, svg: svg, version: chooseVersion };
})(typeof globalThis !== "undefined" ? globalThis : this);
