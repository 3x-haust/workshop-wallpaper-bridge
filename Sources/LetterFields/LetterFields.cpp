#include "LetterFields.h"
#include "msdfgen.h"
#include <vector>

using namespace msdfgen;

extern "C" int letter_field(const double *steps, int count, int width, int height, double scale, double left, double bottom, double range, unsigned char *output) {
    if (width <= 0 || height <= 0 || width > 4096 || height > 4096 || !(scale > 0) || !(range > 0)) return 0;
    Shape shape;
    Contour *contour = nullptr;
    Point2 pen;
    for (int place = 0; place < count;) {
        int kind = (int) steps[place], length = kind == 0 ? 3 : 1 + 2 * kind;
        if (kind < 0 || kind > 3 || place + length > count) return 0;
        const double *values = steps + place + 1;
        place += length;
        Point2 end(values[length - 3], values[length - 2]);
        if (kind == 0) {
            if (!contour || !contour->edges.empty()) contour = &shape.addContour();
            pen = end;
            continue;
        }
        if (!contour) return 0;
        Point2 first(values[0], values[1]), second(values[2 * (kind > 1)], values[2 * (kind > 1) + 1]);
        if (end == pen && (kind < 3 || !crossProduct(first - end, second - end))) continue;
        switch (kind) {
            case 1: contour->addEdge(EdgeHolder(pen, end)); break;
            case 2: contour->addEdge(EdgeHolder(pen, first, end)); break;
            default: contour->addEdge(EdgeHolder(pen, first, second, end));
        }
        pen = end;
    }
    if (!shape.contours.empty() && shape.contours.back().edges.empty()) shape.contours.pop_back();
    if (shape.contours.empty()) return 0;
    shape.normalize();
    shape.orientContours();
    edgeColoringSimple(shape, 3.0);
    std::vector<float> values((size_t) width * height * 3);
    generateMSDF(BitmapRef<float, 3>(values.data(), width, height), shape, SDFTransformation(Projection(Vector2(scale), Vector2(left, bottom)), Range(range)), MSDFGeneratorConfig());
    for (int y = 0; y < height; ++y) {
        const float *row = values.data() + (size_t) (height - 1 - y) * width * 3;
        for (int x = 0; x < width * 3; ++x) {
            int value = (int) (row[x] * 256.f);
            *output++ = (unsigned char) (value < 0 ? 0 : value > 255 ? 255 : value);
        }
    }
    return 1;
}
