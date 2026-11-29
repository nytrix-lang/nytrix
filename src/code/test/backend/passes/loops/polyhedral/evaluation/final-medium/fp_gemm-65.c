/*
 * C evaluation fixture for the bounded polyhedral optimizer.
 */
long kernel(long seed){double a[4225],b[4225],c[4225];for(long i=0;i<65;i++)for(long j=0;j<65;j++){a[i*65+j]=(i+j+seed)&15;b[i*65+j]=(i*3+j)&7;c[i*65+j]=0;}for(long i=0;i<65;i++)for(long j=0;j<65;j++)for(long k=0;k<65;k++)c[i*65+j]+=a[i*65+k]*b[k*65+j];long sum=0;for(long i=0;i<65;i++)for(long j=0;j<65;j++)sum+=(long)c[i*65+j]*(i+j+1);return sum;}
