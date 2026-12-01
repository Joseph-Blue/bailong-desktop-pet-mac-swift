// Bundle with mathjax-full@3.2.2 and esbuild@0.25.12 using --bundle --minify --platform=browser.
import { mathjax } from "mathjax-full/js/mathjax.js";
import { TeX } from "mathjax-full/js/input/tex.js";
import { SVG } from "mathjax-full/js/output/svg.js";
import { liteAdaptor } from "mathjax-full/js/adaptors/liteAdaptor.js";
import { RegisterHTMLHandler } from "mathjax-full/js/handlers/html.js";
import "mathjax-full/js/input/tex/ams/AmsConfiguration.js";
import "mathjax-full/js/input/tex/newcommand/NewcommandConfiguration.js";

const adaptor = liteAdaptor();
RegisterHTMLHandler(adaptor);
globalThis.renderPetFormula = (source, display) => {
    const tex = new TeX({ packages: ["base", "ams", "newcommand"], formatError: (_, error) => { throw error; } });
    const document = mathjax.document("", { InputJax: tex, OutputJax: new SVG({ fontCache: "none" }) });
    const node = adaptor.firstChild(document.convert(source, { display }));
    const [x, y, width, height] = adaptor.getAttribute(node, "viewBox").split(/\s+/).map(Number);
    // MathJax SVG paths use 1000 units per em. Native TextKit supplies the final font size.
    adaptor.setAttribute(node, "width", width * 0.032);
    adaptor.setAttribute(node, "height", height * 0.032);
    return { svg: adaptor.outerHTML(node), width, height, depth: y + height };
};
