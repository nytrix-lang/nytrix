/*
 * C evaluation fixture for the bounded polyhedral optimizer.
 */
long kernel(long seed){double a[2304],b[2304],c[2304];for(long i=0;i<48;i++)for(long j=0;j<48;j++){a[i*48+j]=(i+j+seed)&15;b[i*48+j]=(i*3+j)&7;c[i*48+j]=0;}for(long i=0;i<48;i++)for(long j=0;j<48;j++)for(long k=0;k<48;k++)c[i*48+j]+=a[i*48+k]*b[j*48+k];long sum=0;for(long i=0;i<48;i++)for(long j=0;j<48;j++)sum+=(long)c[i*48+j]*(i+j+1);return sum;}
