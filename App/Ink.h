#pragma once
#include <stdint.h>
// Output capacity in bytes: width * height * (mode == 1 ? 4 : 16).
int repairInk(const uint8_t *input,uint8_t *output,int width,int height,int mode);
