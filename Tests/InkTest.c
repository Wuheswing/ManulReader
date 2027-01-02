#include "Ink.h"
#include <stdlib.h>
#include <assert.h>
#include <string.h>
#include <stdio.h>
int main(void) {
    for(int w=1;w<=65;w++){
        int h=w+1,n=w*h*4;
        uint8_t *input=malloc(n), *clean=malloc(n), *sr=malloc(4*n), *soft=malloc(4*n);
        for(int i=0;i<n;i+=4){
            int x=(i/4)%w;
            input[i]=input[i+1]=input[i+2]=((x%9<4)?40:209)+((i*7)%29);
            input[i+3]=255;
        }
        assert(repairInk(input,clean,w,h,1));
        assert(repairInk(input,sr,w,h,2));
        assert(repairInk(input,soft,w,h,3));
        if(w>32){
            assert(memcmp(input,clean,n)!=0);
            assert(memcmp(sr,soft,4*n)!=0);
            int detail=0;
            for(int i=0;i<4*n;i+=8)detail+=(sr[i]!=sr[i+4]);
            assert(detail>n/10);
        }
        for(int i=3;i<n;i+=4)assert(clean[i]==255);
        for(int i=3;i<4*n;i+=4)assert(sr[i]==255 && soft[i]==255);
        assert(repairInkCompact(input,clean,w,h,2));
        for(int i=3;i<n;i+=4) assert(clean[i]==255);
        assert(repairInkCompact(input,clean,w,h,3));
        memset(input,255,n);
        assert(repairInkCompact(input,clean,w,h,2));
        assert(memcmp(input,clean,n)==0);
        free(input);free(clean);free(sr);free(soft);
    }
    // A synthetic soft ink edge should regain contrast in the resolved output.
    uint8_t page[12*12*4], result[12*12*4];
    const int line[]={255,255,255,245,197,65,65,197,245,255,255,255};
    for(int i=0;i<144;i++){
        memset(page+i*4,line[i%12],3);
        page[i*4+3]=255;
    }
    assert(repairInkCompact(page,result,12,12,2));
    assert(result[4*(6*12+4)]-result[4*(6*12+5)]>132);
    puts("PASS compact ink edge contrast and flat paper");
    puts("PASS denoise, distinct 2x subpixel heads, odd widths and alpha");
}
