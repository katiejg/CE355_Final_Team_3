from PIL import Image
import sys

# Each PPM file is an argument to the Python script
for arg in sys.argv[1:]:
    filename = (arg.split("."))[0]
    Image.open(arg).save(filename + ".png")
