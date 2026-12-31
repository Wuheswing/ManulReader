#include "Ink.h"
#include "InkWeights.h"
#include <stdlib.h>
#include <math.h>
#include <simd/simd.h>

// 5x5 convolution, 24 ReLUs, 1x1 regression. Reuse luminance for all color channels.
void repairInk(uint8_t *rgba, int width, int height, float strength) {
    float *luma = malloc(sizeof(float)*width*height);
    if(!luma) return;
    for(int i=0;i<width*height;i++){
        uint8_t *rgb=rgba+4*i;
        luma[i]=(rgb[0]*.299f+rgb[1]*.587f+rgb[2]*.114f)/255;
    }
    simd_float4 kernels[25][6], bias[6], output[6];
    __builtin_memcpy(kernels,inWeight,sizeof kernels);
    __builtin_memcpy(bias,hiddenBias,sizeof bias);
    __builtin_memcpy(output,outWeight,sizeof output);
    for(int y=2;y<height-2;y++) for(int x=2;x<width-2;x++){
        int i=y*width+x;
        simd_float4 hidden[6];
        __builtin_memcpy(hidden,bias,sizeof hidden);
        for(int j=0;j<25;j++){
            float delta=3*(luma[i+(j/5-2)*width+(j%5-2)]-luma[i]);
            for(int k=0;k<6;k++) hidden[k]+=kernels[j][k]*delta;
        }
        float adjustment=outBias[0];
        for(int k=0;k<6;k++) adjustment+=simd_dot(simd_max(hidden[k],(simd_float4){0,0,0,0}),output[k]);
        float shift=255*strength*fminf(.2f,fmaxf(-.2f,adjustment));
        for(int k=0;k<3;k++) {
            float value=rgba[4*i+k]+shift;
            rgba[4*i+k]=(uint8_t)fmaxf(0,fminf(255,value+.5f));
        }
    }
    free(luma);
}
