/*
 * C evaluation fixture for the bounded polyhedral optimizer.
 */
long kernel(long seed){double a[2401],b[2401],c[2401];for(long i=0;i<49;i++)for(long j=0;j<49;j++){a[i*49+j]=(i+j+seed)&15;b[i*49+j]=(i*3+j)&7;c[i*49+j]=0;}for(long i=0;i<49;i++)for(long j=0;j<49;j++)for(long k=0;k<49;k++)c[i*49+j]+=a[i*49+k]*b[j*49+k];long sum=0;for(long i=0;i<49;i++)for(long j=0;j<49;j++)sum+=(long)c[i*49+j]*(i+j+1);return sum;}
