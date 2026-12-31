#ifndef LETTER_FIELDS_H
#define LETTER_FIELDS_H

#ifdef __cplusplus
extern "C" {
#endif

/// Writes how far each dot of a picture is from the edge of a letter, in three parts that keep its corners sharp.
/// `steps` holds `count` numbers: 0 x y starts an outline, 1 x y is a line, 2 and 3 are curves with one and two points between.
/// A dot at `x` of the outline lies at `(x + left) * scale` of the picture; distances of `range` fill it from 0 to 255. The first row is the highest.
/// Returns 0 if there is nothing to draw.
int letter_field(const double *steps, int count, int width, int height, double scale, double left, double bottom, double range, unsigned char *output);

#ifdef __cplusplus
}
#endif

#endif
