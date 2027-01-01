#include "Ink.h"
#include "InkWeights.h"
#include <stdlib.h>
#include <math.h>
#include <simd/simd.h>

// 5x5 convolution, 24 ReLUs, 1x1 regression. Reuse luminance for all color channels.
void repairInk(uint8_t *rgba, int width, int height, float strength, int detail) {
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
    // The half-size pass handles blur wider than the native 5x5 window.
    // Store the predicted residual, not downsampled RGB, to retain screentones.
    int w=width/2,h=height/2;
    float *coarse=detail && w>=5 && h>=5 ? malloc(sizeof(float)*w*h) : NULL;
    float *residual=coarse ? calloc((size_t)w*h,sizeof(float)) : NULL;
    if(residual){
        for(int y=0;y<h;y++) for(int x=0;x<w;x++){
            int i=2*y*width+2*x;
            coarse[y*w+x]=.25f*(luma[i]+luma[i+1]+luma[i+width]+luma[i+width+1]);
        }
    }
    for(int pass=residual ? 1:0;pass>=0;pass--){
      int cols=pass?w:width, rows=pass?h:height;
      const float *src=pass?coarse:luma;
      for(int y=2;y<rows-2;y++) for(int x=2;x<cols-2;x++){
        int i=y*cols+x;
        simd_float4 hidden[6];
        __builtin_memcpy(hidden,bias,sizeof hidden);
        for(int j=0;j<25;j++){
            float delta=3*(src[i+(j/5-2)*cols+(j%5-2)]-src[i]);
            for(int k=0;k<6;k++) hidden[k]+=kernels[j][k]*delta;
        }
        float adjustment=outBias[0];
        for(int k=0;k<6;k++) adjustment+=simd_dot(simd_max(hidden[k],(simd_float4){0,0,0,0}),output[k]);
        if(pass){ residual[i]=adjustment;continue; }
        float correction=strength*adjustment;
        if(residual){
            int p=((y-1)/2)*w+(x-1)/2;
            float fx=(x&1) ? .25f:.75f, fy=(y&1) ? .25f:.75f;
            float a=residual[p]*(1-fx)+residual[p+1]*fx;
            float b=residual[p+w]*(1-fx)+residual[p+w+1]*fx;
            float broad=a*(1-fy)+b*fy;
            float average=.25f*(src[i-1]+src[i+1]+src[i-cols]+src[i+cols]);
            float edge=src[i]-average;
            // Avoid amplifying grain on flat paper and halos at sharp outlines.
            float weight=fminf(1.f,fabsf(edge)*13.f);
            correction+=.58f*broad+.29f*edge*weight;
            float low=fminf(fminf(src[i-1],src[i+1]),fminf(src[i-cols],src[i+cols]));
            float high=fmaxf(fmaxf(src[i-1],src[i+1]),fmaxf(src[i-cols],src[i+cols]));
            correction=fminf(fmaxf(high,src[i])+.045f-src[i],
                             fmaxf(fminf(low,src[i])-.045f-src[i],correction));
        }
        float shift=255*fminf(.23f,fmaxf(-.23f,correction));
        for(int k=0;k<3;k++) {
            float value=rgba[4*i+k]+shift;
            rgba[4*i+k]=(uint8_t)fmaxf(0,fminf(255,value+.5f));
        }
    }
    }
    free(residual);
    free(coarse);
    free(luma);
}
