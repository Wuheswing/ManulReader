#include "Ink.h"
#include "InkWeights.h"
#include <stdlib.h>
#include <math.h>
#include <simd/simd.h>
#include <dispatch/dispatch.h>

// One 5x5 convolution. The two output heads predict the four luminance
// residuals for a 2x2 block in reading order, with different edge profiles.
typedef struct {
    const uint8_t *input;
    uint8_t *output;
    int w,h,mode,compact;
    float *lum;
    simd_float4 weights[25][8],bias[8],head[4][8];
    float offset[4];
} InkJob;

static inline uint8_t byte(float v) {
    return (uint8_t)fmaxf(0,fminf(255,v+.5f));
}

static void stripe(void *context,size_t block) {
    const InkJob *job=context;
    const int w=job->w,h=job->h,up=job->mode>1;
    const float *lum=job->lum;
    const int last=(int)block*32+32;
    for(int y=(int)block*32;y<last && y<h;y++) for(int x=0;x<w;x++) {
        const int i=y*w+x;
        const uint8_t *pixel=job->input+4*i;
        float shift[4]={0};
        if(x>=2 && y>=2 && x<w-2 && y<h-2 &&
           (lum[i-1]!=lum[i] || lum[i+1]!=lum[i] || lum[i-w]!=lum[i] || lum[i+w]!=lum[i] ||
            lum[i-w-1]!=lum[i] || lum[i-w+1]!=lum[i] || lum[i+w-1]!=lum[i] || lum[i+w+1]!=lum[i])){
            simd_float4 hidden[8];
            __builtin_memcpy(hidden,job->bias,sizeof hidden);
            for(int j=0;j<25;j++){
                float delta=2*(lum[i+(j/5-2)*w+(j%5-2)]-lum[i]);
                for(int k=0;k<8;k++) hidden[k]+=job->weights[j][k]*delta;
            }
            for(int k=0;k<8;k++) hidden[k]=simd_max(hidden[k],(simd_float4){0,0,0,0});
            for(int s=0;s<(up?4:1);s++){
                float adjustment=job->offset[s];
                for(int k=0;k<8;k++) adjustment+=simd_dot(hidden[k],job->head[s][k]);
                shift[s]=255*fminf(.55f,fmaxf(-.55f,adjustment));
            }
        }
        if(!up){
            // Limit the residual to suppress noise without forcing outlines.
            const float clean=(lum[i-(x>0)]+lum[i+(x<w-1)]+lum[i-(y>0?w:0)]+lum[i+(y<h-1?w:0)])*.25f;
            const float noise=255*(clean-lum[i]);
            float blend=.36f*fmaxf(0,1-fabsf(noise)/26);
            float d=blend*noise+(1-blend)*fmaxf(-19,fminf(19,shift[0]));
            for(int k=0;k<3;k++) job->output[4*i+k]=byte(pixel[k]+d);
            job->output[4*i+3]=pixel[3];
            continue;
        }
        // Boost intermediate tones on ink edges only. Stay gentle on paper
        // grain, saturated colors, hard transitions and the soft-line head.
        float a=lum[i-(x>0)],b=lum[i+(x<w-1)];
        float c=lum[i-(y>0?w:0)],d0=lum[i+(y<h-1?w:0)];
        float edge=lum[i]-.25f*(a+b+c+d0);
        float gate=fminf(1,fmaxf(0,(fabsf(edge)-.015f)*24));
        float chroma=fmaxf(pixel[0],fmaxf(pixel[1],pixel[2]))-fminf(pixel[0],fminf(pixel[1],pixel[2]));
        float gain=(job->mode==2?.28f:.075f)*gate*fmaxf(0,1-chroma/72);
        float boost=fmaxf(-14,fminf(14,255*gain*edge));
        if(job->compact) {
            // Resolve a predicted block at source resolution without allocating
            // the entire 2x spread or reducing the model input beforehand.
            float delta=.25f*(shift[0]+shift[1]+shift[2]+shift[3])+boost;
            for(int k=0;k<3;k++) job->output[4*i+k]=byte(pixel[k]+delta);
            job->output[4*i+3]=pixel[3];
            continue;
        }
        for(int s=0;s<4;s++){
            int dx=(s&1)?(x<w-1):-(x>0);
            int dy=(s&2)?(y<h-1?w:0):-(y>0?w:0);
            int j=i+dx,l=i+dy,m=i+dx+dy;
            uint8_t *dest=job->output+4*((2*y+(s>>1))*2*w+2*x+(s&1));
            // Bilinear chroma + learned high-resolution luminance.
            float bilinear=.1875f*(lum[j]+lum[l])+.0625f*lum[m]+.5625f*lum[i];
            float d=shift[s]+boost+255*(lum[i]-bilinear);
            for(int k=0;k<3;k++){
                float v=.5625f*pixel[k]+.1875f*(job->input[4*j+k]+job->input[4*l+k])+.0625f*job->input[4*m+k];
                dest[k]=byte(v+d);
            }
            dest[3]=255;
        }
    }
}

static int runInk(const uint8_t *input,uint8_t *output,int width,int height,int mode,int compact) {
    if(!input || !output || width<=0 || height<=0 || width>16384 || height>16384 ||
       (size_t)width*height>32000000 || mode<1 || mode>3) return 0;
    InkJob job={.input=input,.output=output,.w=width,.h=height,.mode=mode,.compact=compact};
    job.lum=malloc(sizeof(float)*width*height);
    if(!job.lum) return 0;
    for(int i=0;i<width*height;i++){
        const uint8_t *rgb=input+4*i;
        job.lum[i]=(rgb[0]*.299f+rgb[1]*.587f+rgb[2]*.114f)/255;
    }
    __builtin_memcpy(job.weights,inWeight,sizeof job.weights);
    __builtin_memcpy(job.bias,hiddenBias,sizeof job.bias);
    int start=mode==3?4:0;
    __builtin_memcpy(job.head,&outWeight[start*32],sizeof job.head);
    __builtin_memcpy(job.offset,&outBias[start],sizeof job.offset);
    if(mode==1){
        for(int k=0;k<8;k++)job.head[0][k]=(job.head[0][k]+job.head[1][k]+job.head[2][k]+job.head[3][k])*.25f;
        job.offset[0]=(outBias[0]+outBias[1]+outBias[2]+outBias[3])*.25f;
    }
    dispatch_apply_f((height+31)/32,dispatch_get_global_queue(QOS_CLASS_USER_INITIATED,0),&job,stripe);
    free(job.lum);
    return 1;
}

int repairInk(const uint8_t *input,uint8_t *output,int width,int height,int mode) {
    return runInk(input,output,width,height,mode,0);
}

int repairInkCompact(const uint8_t *input,uint8_t *output,int width,int height,int mode) {
    return runInk(input,output,width,height,mode,1);
}
