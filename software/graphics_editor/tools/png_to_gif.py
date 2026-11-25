# Reference: http://propolis.io/articles/make-animated-gif-using-python.html
from PIL import Image
import glob

# create an empty list called images
images = []
# TODO: replace with local filepath
filepath = "./CE355_Final_Team_3/software/graphics_editor"

# get all the images in the 'images for gif' folder
for filename in sorted(glob.glob(filepath + '/*.png')): # loop through all png files in the folder
    im = Image.open(filename) # open the image
    im_small = im.resize((1200, 1500), resample=0) # resize them to make them a bit smaller
    images.append(im_small) # add the image to the list

# calculate the frame number of the last frame (ie the number of images)
last_frame = (len(images))

# create 5 extra copies of the last frame (to make the gif spend longer on the most recent data)
for x in range(0, 4):
    im = images[last_frame-1]
    images.append(im)

# save as a gif
images[0].save(filepath + '/out.gif',
               save_all=True, append_images=images[1:], optimize=False, duration=500, loop=1)
