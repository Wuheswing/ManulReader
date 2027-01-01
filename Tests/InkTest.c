#include "Ink.h"
#include <stdlib.h>
#include <assert.h>
#include <string.h>
#include <stdio.h>

int main(void) {
    for(int w=6;w<=65;w++){
        int h=w+1,n=w*h*4;
        uint8_t *input=malloc(n), *detail=malloc(n);
        for(int i=0;i<n;i+=4){
            int x=(i/4)%w;
            input[i]=input[i+1]=input[i+2]=((x%9<4)?40:209)+((i*7)%29);
            input[i+3]=255;
        }
        memcpy(detail,input,n);
        repairInk(input,w,h,1.15f,0);
        repairInk(detail,w,h,1.15f,1);
        if(w>32) assert(memcmp(input,detail,n)!=0);
        for(int i=3;i<n;i+=4) assert(detail[i]==255);
        free(input);free(detail);
    }
    puts("PASS dual scale inference, alpha, odd and even dimensions");
}
